# frozen_string_literal: true

require_relative "../test_helper"
require "cuecard/providers/gemini"

class GeminiProviderTest < Minitest::Test
  def setup
    @state_dir = Dir.mktmpdir("cuecard-gemini")
    @provider = Cuecard::Providers::Gemini.new
    @app = Cuecard::App.new(
      providers: [@provider],
      state_dir: @state_dir,
      delay: 0,
      seed: 17,
      stream_chunks: 3
    )
    @mock = Rack::MockRequest.new(Rack::Lint.new(@app))
  end

  def teardown
    FileUtils.remove_entry(@state_dir) if @state_dir && File.exist?(@state_dir)
  end

  def post_gemini(path, payload)
    @mock.post(path, "CONTENT_TYPE" => "application/json", "HTTP_X_GOOG_API_KEY" => "goog-test",
                     input: JSON.generate(payload))
  end

  def parse_sse(body)
    body.split("\n\n").filter_map do |block|
      next if block.strip.empty?

      event = nil
      raw_data = nil
      block.each_line do |line|
        event = line.delete_prefix("event: ").strip if line.start_with?("event:")
        raw_data = line.delete_prefix("data: ").strip if line.start_with?("data:")
      end
      { event: event, data: JSON.parse(raw_data) }
    end
  end

  def test_match_and_metadata
    assert_equal :gemini, @provider.name
    assert_equal ["https://generativelanguage.googleapis.com/v1beta"], @provider.base_urls
    assert @provider.match?("POST", "/v1beta/models/gemini-2.5-flash:generateContent")
    assert @provider.match?("POST", "/v1/models/gemini-2.5-flash:streamGenerateContent")
    assert @provider.match?("POST", "/models/gemini-2.5-pro:generateContent")
    refute @provider.match?("GET", "/v1beta/models/gemini-2.5-flash:generateContent")
    refute @provider.match?("POST", "/v1beta/models/gemini-2.5-flash:other")
  end

  def test_camel_case_request_parsing
    res = post_gemini(
      "/v1beta/models/gemini-2.5-flash:generateContent?key=abc",
      systemInstruction: { parts: [{ text: "Sys camel" }] },
      contents: [
        { role: "user", parts: [{ text: "Describe" }, { inlineData: { mimeType: "image/png", data: "aaa" } }] },
        { role: "user", parts: [{ functionResponse: { name: "lookup", response: { ok: true } } }] }
      ],
      generationConfig: { responseJsonSchema: { type: "object", properties: { label: { type: "string" } } } },
      tools: [{ functionDeclarations: [{ name: "lookup", parametersJsonSchema: { type: "object" } }] }],
      toolConfig: { functionCallingConfig: { mode: "ANY", allowedFunctionNames: ["lookup"] } }
    )
    assert_equal 200, res.status
    req = @app.recorder.last_request
    assert_equal [:gemini, :generate_content, "gemini-2.5-flash"], [req.provider, req.endpoint, req.model]
    assert_equal ["Sys camel", "Describe", 1, true, true],
                 [req.system, req.prompt_text, req.images_count, req.has_tool_results?, req.json_mode?]
    assert_equal({ mode: :tool, name: "lookup" }, req.tool_choice)
  end

  def test_snake_case_request_parsing_and_openapi_schema
    res = post_gemini(
      "/v1/models/gemini-2.5-pro:generateContent",
      system_instruction: { parts: [{ text: "Sys snake" }] },
      contents: [{ parts: [{ text: "Hi" }, { inline_data: { mime_type: "image/jpeg", data: "bbb" } }] }],
      generation_config: { response_schema: { type: "OBJECT", properties: { count: { type: "INTEGER" } } } },
      tools: [{ function_declarations: [{ name: "calc", parameters_json_schema: { type: "object" } }] }],
      tool_config: { function_calling_config: { mode: "none" } }
    )
    assert_equal 200, res.status
    req = @app.recorder.last_request
    assert_equal ["Sys snake", "Hi", 1, true], [req.system, req.prompt_text, req.images_count, req.json_mode?]
    assert_equal({ mode: :none, name: nil }, req.tool_choice)
    parsed = JSON.parse(JSON.parse(res.body).dig("candidates", 0, "content", "parts", 0, "text"))
    assert_instance_of Integer, parsed["count"]
  end

  def test_non_streaming_text_and_tool_call
    @app.responders.on_prompt("hello") { Cuecard.text("Hi Gemini!", usage: { input_tokens: 5, output_tokens: 4 }) }
    res = post_gemini("/v1beta/models/gemini-2.5-flash:generateContent",
                      contents: [{ role: "user", parts: [{ text: "hello" }] }])
    body = JSON.parse(res.body)
    assert_equal "gemini-2.5-flash", body["modelVersion"]
    assert_match(/\Aresp_cuecard_/, body["responseId"])
    assert_equal "STOP", body.dig("candidates", 0, "finishReason")
    assert_equal [{ "text" => "Hi Gemini!" }], body.dig("candidates", 0, "content", "parts")
    assert_equal({ "promptTokenCount" => 5, "candidatesTokenCount" => 4, "totalTokenCount" => 9 },
                 body["usageMetadata"])

    @app.responders.on_tool("get_time") { Cuecard.tool_call("get_time", { tz: "UTC" }) }
    res_tool = post_gemini("/v1beta/models/gemini-2.5-flash:generateContent",
                           contents: [{ role: "user", parts: [{ text: "time?" }] }],
                           tools: [{ functionDeclarations: [{ name: "get_time", parameters: { type: "object" } }] }])
    fc = JSON.parse(res_tool.body).dig("candidates", 0, "content", "parts", 0, "functionCall")
    assert_equal({ "name" => "get_time", "args" => { "tz" => "UTC" } }, fc)
  end

  def test_streaming_sse_text
    @app.responders.on_prompt("stream") { Cuecard.text("GeminiStream") }
    res = post_gemini("/v1beta/models/gemini-2.5-flash:streamGenerateContent?alt=sse",
                      contents: [{ role: "user", parts: [{ text: "stream" }] }])
    assert_equal "text/event-stream", res.headers["content-type"]
    refute_includes res.body, "[DONE]"

    frames = parse_sse(res.body)
    assert(frames.all? { |f| f[:event].nil? })
    assert_equal "GeminiStream", frames.map { |f| f[:data].dig("candidates", 0, "content", "parts", 0, "text") }.join
    assert_equal ["STOP", 28], [frames.last[:data].dig("candidates", 0, "finishReason"),
                                frames.last[:data].dig("usageMetadata", "totalTokenCount")]
  end

  def test_streaming_sse_tool_call
    @app.responders.on_tool("search") { Cuecard.tool_call("search", { q: "cuecard" }) }
    body = post_gemini("/v1beta/models/gemini-2.5-flash:streamGenerateContent?alt=sse",
                       contents: [{ role: "user", parts: [{ text: "search" }] }],
                       tools: [{ functionDeclarations: [{ name: "search", parameters: {} }] }]).body
    frames = parse_sse(body)
    assert_equal({ "name" => "search", "args" => { "q" => "cuecard" } },
                 frames.last[:data].dig("candidates", 0, "content", "parts", 0, "functionCall"))
    assert_equal "STOP", frames.last[:data].dig("candidates", 0, "finishReason")
  end

  def test_streaming_json_array_mode
    @app.responders.on_prompt("stream") { Cuecard.text("GeminiArray") }
    res = post_gemini("/v1beta/models/gemini-2.5-flash:streamGenerateContent",
                      contents: [{ role: "user", parts: [{ text: "stream" }] }])
    assert_equal 200, res.status
    assert_equal "application/json; charset=UTF-8", res.headers["content-type"]
    chunks = JSON.parse(res.body)
    assert_equal "GeminiArray", chunks.map { |c| c.dig("candidates", 0, "content", "parts", 0, "text") }.join
    assert_equal "STOP", chunks.last.dig("candidates", 0, "finishReason")
  end

  def test_error_envelopes
    @app.faults.overload_next!(1)
    overload = post_gemini("/v1beta/models/gemini-2.5-flash:generateContent", contents: [])
    assert_equal [503, "UNAVAILABLE"], [overload.status, JSON.parse(overload.body).dig("error", "status")]

    @app.faults.rate_limit_next!(1, retry_after: 2)
    rate = post_gemini("/v1beta/models/gemini-2.5-flash:generateContent", contents: [])
    assert_equal [429, "2"], [rate.status, rate.headers["retry-after"]]
    detail = JSON.parse(rate.body).dig("error", "details", 0)
    assert_equal ["RESOURCE_EXHAUSTED", "type.googleapis.com/google.rpc.RetryInfo", "2s"],
                 [JSON.parse(rate.body).dig("error", "status"), detail["@type"], detail["retryDelay"]]

    @app.faults.fail_next!(400, "Bad arg")
    bad = post_gemini("/v1beta/models/gemini-2.5-flash:generateContent", contents: [])
    assert_equal [400, "INVALID_ARGUMENT"], [bad.status, JSON.parse(bad.body).dig("error", "status")]
  end

  def test_retry_delay_stop_reason_and_headers
    @app.faults.fail_next!(529, "Overloaded")
    ov = post_gemini("/v1beta/models/gemini-3-flash-preview:generateContent", contents: [])
    assert_equal "UNAVAILABLE", JSON.parse(ov.body).dig("error", "status")

    @app.faults.rate_limit_next!(1, retry_after: 0.00001)
    tiny_rl = post_gemini("/v1beta/models/gemini-3-flash-preview:generateContent", contents: [])
    assert_match(/\A\d{1,12}(\.\d{1,9})?s\z/, JSON.parse(tiny_rl.body).dig("error", "details", 0, "retryDelay"))

    @app.responders.on_prompt("max", once: true) do
      Cuecard.text("cut", stop_reason: "length", headers: { "x-gem" => "1" })
    end
    cut = post_gemini("/v1beta/models/models/gemini-3-flash-preview:generateContent",
                      contents: [{ role: "user", parts: [{ text: "max" }] }])
    assert_equal %w[1 MAX_TOKENS], [cut.headers["x-gem"], JSON.parse(cut.body).dig("candidates", 0, "finishReason")]
  end

  def test_embeddings_count_tokens_and_models
    emb = post_gemini("/v1beta/models/text-embedding-004:embedContent",
                      content: { parts: [{ text: "hello" }] }, outputDimensionality: 4)
    assert_equal 4, JSON.parse(emb.body).dig("embedding", "values").size

    batch = post_gemini("/v1beta/models/text-embedding-004:batchEmbedContents",
                        requests: [{ content: { parts: [{ text: "a" }] } }, { content: { parts: [{ text: "b" }] } }])
    assert_equal 2, JSON.parse(batch.body)["embeddings"].size

    tok = post_gemini("/v1beta/models/gemini-3-flash-preview:countTokens",
                      contents: [{ parts: [{ text: "count tokens" }] }])
    assert_operator JSON.parse(tok.body)["totalTokens"], :>, 0
    refute_empty JSON.parse(@mock.get("/v1beta/models").body)["models"]
  end
end
