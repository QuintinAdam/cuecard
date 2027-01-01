# frozen_string_literal: true

require_relative "../test_helper"
require "cuecard/providers/openai"

class OpenAIProviderTest < Minitest::Test
  def setup
    @state_dir = Dir.mktmpdir("cuecard-openai")
    @provider = Cuecard::Providers::OpenAI.new
    @app = Cuecard::App.new(
      providers: [@provider],
      state_dir: @state_dir,
      delay: 0,
      seed: 13,
      stream_chunks: 3
    )
    @mock = Rack::MockRequest.new(Rack::Lint.new(@app))
  end

  def teardown
    FileUtils.remove_entry(@state_dir) if @state_dir && File.exist?(@state_dir)
  end

  def post_json(path, payload)
    @mock.post(path, "CONTENT_TYPE" => "application/json", "HTTP_AUTHORIZATION" => "Bearer sk-test",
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
      parsed = raw_data == "[DONE]" ? "[DONE]" : JSON.parse(raw_data)
      { event: event, data: parsed }
    end
  end

  def responses_request_payload
    {
      model: "gpt-4o",
      instructions: "Be brief",
      input: [
        { role: "user", content: [{ type: "input_text", text: "hello" }, { type: "input_image", image_url: "u" },
                                  { type: "input_file", file_id: "file_1" }] },
        { type: "function_call_output", call_id: "call_1", output: "{}" }
      ],
      tools: [{ type: "function", name: "ping", description: "Ping", parameters: { type: "object" } }],
      tool_choice: { type: "function", name: "ping" }
    }
  end

  def test_match_and_metadata
    assert_equal :openai, @provider.name
    assert_equal ["https://api.openai.com/v1"], @provider.base_urls
    assert @provider.match?("POST", "/v1/responses")
    assert @provider.match?("POST", "/responses")
    assert @provider.match?("POST", "/v1/chat/completions")
    assert @provider.match?("POST", "/chat/completions")
    refute @provider.match?("GET", "/v1/responses")
    refute @provider.match?("POST", "/v1/messages")
  end

  def test_responses_request_parsing
    post_json("/v1/responses", responses_request_payload)
    req = @app.recorder.last_request
    assert_equal [:responses, "Be brief", "hello"], [req.endpoint, req.system, req.prompt_text]
    assert_equal [1, 1, true], [req.images_count, req.documents_count, req.has_tool_results?]
    assert_equal ["ping"], req.tool_names
    assert_equal({ mode: :tool, name: "ping" }, req.tool_choice)
  end

  def test_responses_non_streaming_text
    @app.responders.on_prompt("hello") { Cuecard.text("Hi from Responses") }
    res = post_json("/v1/responses", { model: "gpt-4o", instructions: "Be brief", input: "hello" })

    assert_equal 200, res.status
    assert_match(/\Areq_cuecard_/, res.headers["x-request-id"])
    body = JSON.parse(res.body)
    assert_match(/\Aresp_cuecard_/, body["id"])
    assert_equal %w[response completed], [body["object"], body["status"]]
    assert_equal "Hi from Responses", body.dig("output", 0, "content", 0, "text")
    assert_equal 28, body.dig("usage", "total_tokens")
    assert_equal 0, body.dig("usage", "output_tokens_details", "reasoning_tokens")
  end

  def test_responses_structured_json_and_tool_call
    schema = { "type" => "object", "properties" => { "answer" => { "type" => "string" } } }
    res_json = post_json("/responses", { model: "gpt-4o", input: "Give JSON",
                                         text: { format: { type: "json_schema", name: "reply", schema: schema } } })
    assert_equal "reply", @app.recorder.last_request.schema_name
    parsed = JSON.parse(JSON.parse(res_json.body).dig("output", 0, "content", 0, "text"))
    assert_instance_of String, parsed["answer"]

    @app.responders.on_tool("calc") { Cuecard.tool_call("calc", { x: 2 }, id: "call_42") }
    res_tool = post_json("/v1/responses", { model: "gpt-4o", input: "Calc", tool_choice: "required",
                                            tools: [{ type: "function", name: "calc", parameters: {} }] })
    fc = JSON.parse(res_tool.body)["output"].first
    assert_equal %w[function_call call_42 calc], [fc["type"], fc["call_id"], fc["name"]]
    assert_equal({ "x" => 2 }, JSON.parse(fc["arguments"]))
  end

  def test_responses_streaming_text
    @app.responders.on_prompt("stream text") { Cuecard.text("OneTwoThree") }
    res = post_json("/v1/responses", { model: "gpt-4o", input: "stream text", stream: true })
    assert_equal "text/event-stream", res.headers["content-type"]
    refute_includes res.body, "[DONE]"

    frames = parse_sse(res.body)
    assert(frames.none? { |f| f[:event].nil? })
    assert_equal((0...frames.size).to_a, frames.map { |f| f[:data]["sequence_number"] })
    assert_equal ["response.created", [], "response.completed"],
                 [frames.first[:event], frames.first[:data].dig("response", "output"), frames.last[:event]]
    assert_equal "OneTwoThree", frames.filter_map { |f| f[:data]["delta"] }.join
  end

  def test_responses_streaming_tool_call
    @app.responders.on_tool("lookup") { Cuecard.tool_call("lookup", { q: "ruby" }, id: "call_s1") }
    res = post_json("/v1/responses", { model: "gpt-4o", input: "call tool", stream: true,
                                       tools: [{ type: "function", name: "lookup", parameters: {} }] })
    frames = parse_sse(res.body)
    assert_equal "response.created", frames.first[:event]
    assert_equal [], frames.first[:data].dig("response", "output")
    assert_equal((0...frames.size).to_a, frames.map { |f| f[:data]["sequence_number"] })
    assert_equal "response.completed", frames.last[:event]

    args = frames.select { |f| f[:event] == "response.function_call_arguments.delta" }
                 .map { |f| f[:data]["delta"] }.join
    assert_equal({ "q" => "ruby" }, JSON.parse(args))
  end

  def test_chat_completions_non_streaming_text
    @app.responders.on_prompt("hi") { Cuecard.text("Hello chat!") }
    res = post_json("/v1/chat/completions", {
                      model: "gpt-4o-mini",
                      messages: [{ role: "system", content: "Sys" },
                                 { role: "user", content: [{ type: "text", text: "hi" }, { type: "image_url" }] },
                                 { role: "tool", tool_call_id: "c1", content: "done" }],
                      tools: [{ type: "function", function: { name: "fn1", parameters: {} } }],
                      tool_choice: { type: "function", function: { name: "fn1" } }
                    })

    req = @app.recorder.last_request
    assert_equal [:chat_completions, "Sys", 1, true],
                 [req.endpoint, req.system, req.images_count, req.has_tool_results?]
    assert_equal({ mode: :tool, name: "fn1" }, req.tool_choice)
    body = JSON.parse(res.body)
    assert_equal ["chat.completion", "fp_cuecard", "stop"],
                 [body["object"], body["system_fingerprint"], body.dig("choices", 0, "finish_reason")]
    assert_equal "Hello chat!", body.dig("choices", 0, "message", "content")
  end

  def test_chat_completions_structured_json_and_tool_call
    schema = { "type" => "object", "properties" => { "ok" => { "type" => "boolean" } } }
    res_json = post_json("/chat/completions", {
                           model: "gpt-4o-mini", messages: [{ role: "user", content: "json" }],
                           response_format: { type: "json_schema", json_schema: { name: "flag", schema: schema } }
                         })
    assert_equal "flag", @app.recorder.last_request.schema_name
    assert_includes [true, false], JSON.parse(JSON.parse(res_json.body).dig("choices", 0, "message", "content"))["ok"]

    @app.responders.on_tool("fn1") { Cuecard.tool_call("fn1", { k: "v" }, id: "call_99") }
    res_tool = post_json("/v1/chat/completions", {
                           model: "gpt-4o-mini", messages: [{ role: "user", content: "call" }],
                           tools: [{ type: "function", function: { name: "fn1", parameters: {} } }]
                         })
    tc = JSON.parse(res_tool.body).dig("choices", 0, "message", "tool_calls", 0)
    assert_equal "call_99", tc["id"]
    assert_equal({ "k" => "v" }, JSON.parse(tc.dig("function", "arguments")))
  end

  def test_chat_completions_streaming_text_without_usage
    @app.responders.on_prompt("stream") { Cuecard.text("HelloWorld!") }
    res = post_json("/v1/chat/completions", { model: "gpt-4o-mini", stream: true,
                                              messages: [{ role: "user", content: "stream" }] })
    frames = parse_sse(res.body)
    assert(frames.all? { |f| f[:event].nil? }, "chat completions SSE must not include event: line")
    assert_equal "[DONE]", frames.last[:data]
    chunks = frames[0...-1].map { |f| f[:data] }
    assert(chunks.all? { |d| d["object"] == "chat.completion.chunk" })
    assert(chunks.none? { |d| d["choices"] == [] })
    assert_equal "stop", chunks.last.dig("choices", 0, "finish_reason")
  end

  def test_chat_completions_streaming_tool_call_with_usage
    @app.responders.on_tool("ping") { Cuecard.tool_call("ping", { host: "local" }, id: "call_t") }
    res = post_json("/v1/chat/completions", {
                      model: "gpt-4o-mini", stream: true, stream_options: { include_usage: true },
                      messages: [{ role: "user", content: "call" }],
                      tools: [{ type: "function", function: { name: "ping", parameters: {} } }]
                    })
    frames = parse_sse(res.body)
    assert_equal "[DONE]", frames.last[:data]
    chunks = frames[0...-1].map { |f| f[:data] }
    assert_equal [], chunks.last["choices"]
    assert_equal 28, chunks.last.dig("usage", "total_tokens")
    assert_equal "tool_calls", chunks[-2].dig("choices", 0, "finish_reason")
  end

  def test_error_envelopes
    @app.faults.overload_next!(1)
    overload = post_json("/v1/responses", model: "gpt-4o", input: "hi")
    assert_equal [503, "server_is_overloaded"], [overload.status, JSON.parse(overload.body).dig("error", "code")]

    @app.faults.rate_limit_next!(1, retry_after: 5)
    rate = post_json("/v1/chat/completions", model: "gpt-4o", messages: [])
    assert_equal [429, "5", "rate_limit_exceeded"],
                 [rate.status, rate.headers["retry-after"], JSON.parse(rate.body).dig("error", "code")]

    @app.faults.fail_next!(400, "Bad input")
    bad = post_json("/v1/responses", model: "gpt-4o", input: "hi")
    assert_equal [400, "invalid_request_error"], [bad.status, JSON.parse(bad.body).dig("error", "type")]
    assert_nil JSON.parse(bad.body).dig("error", "param")
  end

  def test_embeddings_models_and_input_tokens
    emb = post_json("/v1/embeddings", model: "text-embedding-3-small", input: %w[alpha beta], dimensions: 6)
    assert_equal [2, 6], [JSON.parse(emb.body)["data"].size, JSON.parse(emb.body)["data"].first["embedding"].size]

    b64 = post_json("/v1/embeddings", model: "text-embedding-3-small", input: "alpha", encoding_format: "base64")
    assert_instance_of String, JSON.parse(b64.body).dig("data", 0, "embedding")
    refute_empty JSON.parse(@mock.get("/v1/models").body)["data"]

    tok = post_json("/v1/responses/input_tokens", model: "gpt-5.4-mini", input: "count me")
    assert_operator JSON.parse(tok.body)["input_tokens"], :>, 0
  end

  def test_responses_stop_reason_system_and_usage
    @app.responders.on_prompt("cut", once: true) do
      Cuecard.text("partial", stop_reason: "length",
                              usage: { input_tokens: 10, output_tokens: 5, cached_tokens: 4, reasoning_tokens: 2 })
    end
    cut = post_json("/v1/responses",
                    model: "gpt-5.4-mini", instructions: "Base",
                    input: [{ role: "developer", content: "Dev" }, { role: "user", content: "cut" }])
    cut_body = JSON.parse(cut.body)
    assert_equal %W[Base\nDev incomplete], [@app.recorder.last_request.system, cut_body["status"]]
    assert_equal [4, 2], [cut_body.dig("usage", "input_tokens_details", "cached_tokens"),
                          cut_body.dig("usage", "output_tokens_details", "reasoning_tokens")]
  end

  def test_responses_sse_logprobs_headers_and_function_call_done_fields
    @app.responders.on_prompt("s1", once: true) { Cuecard.text("hi", headers: { "x-sse" => "1" }) }
    stream = post_json("/v1/responses", model: "gpt-5.4-mini", input: "s1", stream: true)
    assert_equal "1", stream.headers["x-sse"]
    assert_equal [], parse_sse(stream.body).find { |f| f[:event] == "response.output_text.done" }[:data]["logprobs"]

    @app.responders.on_tool("fn", once: true) { Cuecard.tool_call("fn", { a: 1 }) }
    fc_stream = post_json("/v1/responses", model: "gpt-5.4-mini", input: "call", stream: true,
                                           tools: [{ type: "function", name: "fn", parameters: {} }])
    done_frame = parse_sse(fc_stream.body).find { |f| f[:event] == "response.function_call_arguments.done" }
    refute done_frame[:data].key?("name")
  end
end
