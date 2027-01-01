# frozen_string_literal: true

require_relative "../test_helper"
require "cuecard/providers/anthropic"

class AnthropicProviderTest < Minitest::Test
  def setup
    @state_dir = Dir.mktmpdir("cuecard-anthropic")
    @provider = Cuecard::Providers::Anthropic.new
    @app = Cuecard::App.new(
      providers: [@provider],
      state_dir: @state_dir,
      delay: 0,
      seed: 11,
      stream_chunks: 3
    )
    @mock = Rack::MockRequest.new(Rack::Lint.new(@app))
  end

  def teardown
    FileUtils.remove_entry(@state_dir) if @state_dir && File.exist?(@state_dir)
  end

  def post_messages(payload, path: "/v1/messages", headers: {})
    defaults = { "CONTENT_TYPE" => "application/json", "HTTP_X_API_KEY" => "sk-ant-test",
                 "HTTP_ANTHROPIC_VERSION" => "2023-06-01" }
    @mock.post(path, defaults.merge(headers).merge(input: JSON.generate(payload)))
  end

  def parse_sse(body)
    body.split("\n\n").filter_map do |block|
      next if block.strip.empty?

      event = nil
      data = nil
      block.each_line do |line|
        event = line.delete_prefix("event: ").strip if line.start_with?("event:")
        data = line.delete_prefix("data: ").strip if line.start_with?("data:")
      end
      { event: event, data: data ? JSON.parse(data) : nil }
    end
  end

  def multimodal_payload
    {
      model: "claude-sonnet-4-5",
      system: [{ type: "text", text: "Be concise." }, { type: "text", text: "Use English." }],
      messages: [
        { role: "user", content: [{ type: "text", text: "Describe this" }, { type: "image", source: {} },
                                  { type: "document", source: {} }] },
        { role: "user", content: [{ type: "tool_result", tool_use_id: "toolu_1", content: "ok" }] }
      ],
      tools: [{ name: "lookup", description: "Lookup data", input_schema: { type: "object" } }],
      tool_choice: { type: "tool", name: "lookup" }
    }
  end

  def test_match_and_metadata
    assert_equal :anthropic, @provider.name
    assert_equal ["https://api.anthropic.com"], @provider.base_urls
    assert @provider.match?("POST", "/v1/messages")
    assert @provider.match?("POST", "/messages")
    refute @provider.match?("GET", "/v1/messages")
    refute @provider.match?("POST", "/v1/responses")
  end

  def test_auth_headers_and_request_parsing
    headers = { "HTTP_X_API_KEY" => nil, "HTTP_AUTHORIZATION" => "Bearer test-token",
                "HTTP_ANTHROPIC_VERSION" => "2026-10-21" }.compact
    res = post_messages(multimodal_payload, path: "/messages", headers: headers)

    assert_equal 200, res.status
    req = @app.recorder.last_request
    assert_equal :anthropic, req.provider
    assert_equal :messages, req.endpoint
    assert_equal "claude-sonnet-4-5", req.model
    assert_equal "Be concise.\nUse English.", req.system
    assert_equal "Describe this", req.prompt_text
    assert_equal [1, 1, true], [req.images_count, req.documents_count, req.has_tool_results?]
    assert_equal ["lookup"], req.tool_names
    assert_equal({ mode: :tool, name: "lookup" }, req.tool_choice)
  end

  def test_non_streaming_text_response
    @app.responders.on_prompt("hello") { Cuecard.text("Hi there!", usage: { input_tokens: 7, output_tokens: 3 }) }
    res = post_messages({ model: "claude-sonnet-4-5", messages: [{ role: "user", content: "hello" }] })

    assert_equal 200, res.status
    assert_equal "application/json", res.headers["content-type"]
    assert_match(/\Areq_cuecard_/, res.headers["request-id"])

    body = JSON.parse(res.body)
    assert_match(/\Amsg_cuecard_/, body["id"])
    assert_equal %w[message assistant end_turn], [body["type"], body["role"], body["stop_reason"]]
    assert_nil body["stop_sequence"]
    assert_equal [{ "type" => "text", "text" => "Hi there!" }], body["content"]
    assert_equal({ "input_tokens" => 7, "output_tokens" => 3,
                   "cache_creation_input_tokens" => 0, "cache_read_input_tokens" => 0 }, body["usage"])
  end

  def test_structured_json_output_config_and_legacy_output_format
    schema = {
      "type" => "object",
      "properties" => { "verdict" => { "type" => "string" }, "confidence" => { "type" => "number" } }
    }

    res_ga = post_messages({ model: "claude-sonnet-4-5", messages: [{ role: "user", content: "Check" }],
                             output_config: { format: { type: "json_schema", schema: schema } } })
    assert_equal 200, res_ga.status
    assert @app.recorder.last_request.json_mode?
    parsed_ga = JSON.parse(JSON.parse(res_ga.body)["content"].first["text"])
    assert_instance_of String, parsed_ga["verdict"]
    assert_instance_of Float, parsed_ga["confidence"]

    res_legacy = post_messages({ model: "claude-sonnet-4-5", messages: [{ role: "user", content: "Legacy" }],
                                 output_format: { type: "json_schema", schema: schema } })
    assert_equal 200, res_legacy.status
    assert @app.recorder.last_request.json_mode?
    assert_includes JSON.parse(JSON.parse(res_legacy.body)["content"].first["text"]).keys, "verdict"
  end

  def test_non_streaming_tool_call_with_optional_text
    @app.responders.on_tool("get_weather") do
      Cuecard.tool_call("get_weather", { city: "NYC" }, id: "toolu_123", text: "Checking weather.")
    end
    res = post_messages({
                          model: "claude-sonnet-4-5",
                          messages: [{ role: "user", content: "Weather in NYC?" }],
                          tools: [{ name: "get_weather", input_schema: { type: "object" } }],
                          tool_choice: { type: "any" }
                        })

    assert_equal 200, res.status
    body = JSON.parse(res.body)
    assert_equal "tool_use", body["stop_reason"]
    assert_equal [
      { "type" => "text", "text" => "Checking weather." },
      { "type" => "tool_use", "id" => "toolu_123", "name" => "get_weather", "input" => { "city" => "NYC" } }
    ], body["content"]
  end

  def test_streaming_text_sse_frames
    @app.responders.on_prompt("stream") { Cuecard.text("AlphaBetaGamma") }
    res = post_messages({ model: "claude-sonnet-4-5", stream: true, messages: [{ role: "user", content: "stream" }] })
    assert_equal [200, "text/event-stream"], [res.status, res.headers["content-type"]]
    assert res.body.end_with?("\n\n")

    frames = parse_sse(res.body)
    events = frames.map { |f| f[:event] }
    assert(events.none? { |e| e.to_s.empty? }, "every frame must have event: line")
    assert_equal %w[message_start content_block_start ping], events[0, 3]
    assert_equal %w[content_block_stop message_delta message_stop], events[-3, 3]
    text = frames.filter_map { |f| f[:data].dig("delta", "text") }.join
    assert_equal %w[AlphaBetaGamma end_turn], [text, frames[-2][:data].dig("delta", "stop_reason")]
  end

  def test_streaming_tool_call_sse_frames
    @app.responders.on_tool("search") do
      Cuecard.tool_call("search", { query: "cuecard", limit: 5 }, id: "toolu_stream", text: "Searching.")
    end
    res = post_messages({ model: "claude-sonnet-4-5", stream: true,
                          messages: [{ role: "user", content: "search" }],
                          tools: [{ name: "search", input_schema: { type: "object" } }] })

    frames = parse_sse(res.body)
    events = frames.map { |f| f[:event] }
    assert(events.none?(&:nil?))
    assert_equal %w[message_start message_stop], [events.first, events.last]
    assert_equal [2, 2, 2], [events.count("content_block_start"), events.count("ping"),
                             events.count("content_block_stop")]
    deltas = frames.select { |f| f[:data].dig("delta", "type") == "input_json_delta" }
    assert_equal({ "query" => "cuecard", "limit" => 5 },
                 JSON.parse(deltas.map { |f| f[:data].dig("delta", "partial_json") }.join))
    assert_equal "tool_use", frames[-2][:data].dig("delta", "stop_reason")
  end

  def test_overload_and_rate_limit_errors
    @app.faults.overload_next!(1)
    overload = post_messages({ model: "claude-sonnet-4-5", messages: [] })
    assert_equal 529, overload.status
    overload_body = JSON.parse(overload.body)
    assert_equal "overloaded_error", overload_body.dig("error", "type")
    assert_equal overload.headers["request-id"], overload_body["request_id"]

    @app.faults.rate_limit_next!(1, retry_after: 4)
    rate = post_messages({ model: "claude-sonnet-4-5", messages: [] })
    assert_equal 429, rate.status
    assert_equal "4", rate.headers["retry-after"]
    assert_equal "rate_limit_error", JSON.parse(rate.body).dig("error", "type")
  end

  def test_bad_request_and_api_errors
    @app.faults.fail_next!(400, "Bad request")
    bad = post_messages({ model: "claude-sonnet-4-5", messages: [] })
    assert_equal 400, bad.status
    assert_equal "invalid_request_error", JSON.parse(bad.body).dig("error", "type")

    @app.faults.fail_next!(500, "Boom")
    internal = post_messages({ model: "claude-sonnet-4-5", messages: [] })
    assert_equal 500, internal.status
    assert_equal "api_error", JSON.parse(internal.body).dig("error", "type")
  end

  def test_full_error_matrix_and_custom_error_type
    { 401 => "authentication_error", 402 => "billing_error", 403 => "permission_error",
      404 => "not_found_error", 413 => "request_too_large", 504 => "timeout_error" }.each do |code, expected|
      @app.faults.fail_next!(code, "err #{code}")
      res = post_messages({ model: "claude-sonnet-4-6", messages: [] })
      assert_equal expected, JSON.parse(res.body).dig("error", "type")
    end

    @app.responders.on_prompt("err429", once: true) { Cuecard.error(429, "slow", headers: { "x-extra" => "yes" }) }
    custom_err = post_messages({ model: "claude-sonnet-4-6", messages: [{ role: "user", content: "err429" }] })
    assert_equal %w[rate_limit_error yes], [JSON.parse(custom_err.body).dig("error", "type"),
                                            custom_err.headers["x-extra"]]
  end

  def test_cache_tokens_and_tool_prefix
    @app.responders.on_prompt("cached", once: true) do
      Cuecard.text("hi", usage: { input_tokens: 10, output_tokens: 5,
                                  cache_creation_input_tokens: 20, cache_read_input_tokens: 100 },
                         headers: { "x-stream-hdr" => "ok" })
    end
    stream = post_messages({ model: "claude-sonnet-4-6", stream: true,
                             messages: [{ role: "user", content: "cached" }] })
    assert_equal "ok", stream.headers["x-stream-hdr"]
    msg_start = parse_sse(stream.body).first[:data].dig("message", "usage")
    assert_equal [20, 100], [msg_start["cache_creation_input_tokens"], msg_start["cache_read_input_tokens"]]

    @app.responders.on_tool("lookup", once: true) { Cuecard.tool_call("lookup", id: nil, key: "v") }
    tu = post_messages({ model: "claude-sonnet-4-6", messages: [{ role: "user", content: "t" }],
                         tools: [{ name: "lookup", input_schema: { type: "object" } }] })
    assert_match(/\Atoolu_cuecard_/, JSON.parse(tu.body)["content"].first["id"])
  end

  def test_count_tokens_models_and_non_hash_output_config
    counted = post_messages({ model: "claude-sonnet-4-6", messages: [{ role: "user", content: "hello world" }] },
                            path: "/v1/messages/count_tokens")
    assert_operator JSON.parse(counted.body)["input_tokens"], :>, 0
    refute_empty JSON.parse(@mock.get("/v1/models").body)["data"]
    assert_equal 200, post_messages({ model: "claude-sonnet-4-6", output_config: "bad", messages: [] }).status
  end
end
