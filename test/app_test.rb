# frozen_string_literal: true

require_relative "test_helper"

class AppTest < Minitest::Test
  def setup
    @log = StringIO.new
    @state_dir = Dir.mktmpdir("cuecard-app")
    @app = Cuecard::App.new(
      providers: [TestEchoProvider::Adapter.new],
      state_dir: @state_dir,
      delay: 0,
      seed: 7,
      log: @log
    )
    @linted = Rack::Lint.new(@app)
    @mock = Rack::MockRequest.new(@linted)
  end

  def teardown
    FileUtils.remove_entry(@state_dir) if @state_dir && File.exist?(@state_dir)
  end

  def post_echo(payload)
    @mock.post("/v1/echo", input: JSON.generate(payload), "CONTENT_TYPE" => "application/json")
  end

  def test_health_and_request_introspection
    health = @mock.get("/health")
    assert_equal 200, health.status
    body = JSON.parse(health.body)
    assert_equal "ok", body["status"]
    assert_equal ["echo"], body["providers"]

    post_echo(model: "echo-1", messages: [{ role: "user", content: "hi" }])
    recorded = JSON.parse(@mock.get("/_cuecard/requests").body)
    assert_equal 1, recorded["requests"].size

    deleted = @mock.delete("/_cuecard/requests")
    assert_equal 204, deleted.status
    assert_empty JSON.parse(@mock.get("/_cuecard/requests").body)["requests"]
  end

  def test_schema_synthesis_and_logging
    res = post_echo(
      model: "echo-1",
      schema: {
        "type" => "object",
        "properties" => { "label" => { "type" => "string" }, "score" => { "type" => "integer", "minimum" => 1 } }
      }
    )

    assert_equal 200, res.status
    data = JSON.parse(res.body)["json"]
    assert_instance_of String, data["label"]
    assert_operator data["score"], :>=, 1
    assert_match(%r{\[cuecard\] echo/echo-1 keys=label,score 200}, @log.string)
  end

  def test_streaming_sse_and_fault_injection
    @app.faults.rate_limit_next!(1, retry_after: 3)
    err_res = post_echo(model: "echo-1", messages: [{ role: "user", content: "hi" }])
    assert_equal 429, err_res.status
    assert_equal "3", err_res.headers["retry-after"]

    stream_res = post_echo(model: "echo-1", stream: true, messages: [{ role: "user", content: "stream me" }])
    assert_equal 200, stream_res.status
    assert_equal "text/event-stream", stream_res.headers["content-type"]
    assert_includes stream_res.body, "data: [DONE]\n\n"
  end

  def test_tool_auto_call_policy
    res_auto = post_echo(model: "echo-1", tools: [{ name: "ping", input_schema: { type: "object" } }])
    assert_nil JSON.parse(res_auto.body)["tool_calls"]

    res_forced = post_echo(
      model: "echo-1",
      tools: [{ name: "ping", input_schema: { type: "object", properties: { host: { type: "string" } } } }],
      tool_choice: { mode: "tool", name: "ping" }
    )
    calls = JSON.parse(res_forced.body)["tool_calls"]
    assert_equal 1, calls.size
    assert_equal "ping", calls.first["name"]
    assert_instance_of String, calls.first.dig("arguments", "host")
  end

  def test_not_found_and_invalid_json
    not_found = @mock.post("/v1/unknown", input: "{}")
    assert_equal 404, not_found.status
    assert_includes not_found.body, "POST /v1/echo"

    bad_json = @mock.post("/v1/echo", input: "{not json")
    assert_equal 400, bad_json.status

    non_obj = @mock.post("/v1/echo", input: "[1,2,3]")
    assert_equal 400, non_obj.status

    bad_utf8 = @mock.post("/v1/echo", input: (+"\xFF\xFE").b)
    assert_equal 400, bad_utf8.status
  end

  def test_options_head_error_headers_and_json_nil
    cors = @mock.options("/v1/echo")
    assert_equal [204, "*"], [cors.status, cors.headers["access-control-allow-origin"]]

    head = @mock.head("/health")
    assert_equal [200, ""], [head.status, head.body]

    @app.responders.on_prompt("hdr", once: true) do
      Cuecard.error(429, "slow down", headers: { "x-custom" => "keep" })
    end
    err = post_echo(model: "echo-1", messages: [{ role: "user", content: "hdr" }])
    assert_equal [429, "keep", "rate_limit_error"],
                 [err.status, err.headers["x-custom"], JSON.parse(err.body).dig("error", "type")]

    assert Cuecard.json(nil).json?
    assert_equal "null", Cuecard.json(nil).content_text
  end

  def test_provider_override_and_recorder_validation
    override = Class.new(TestEchoProvider::Adapter) do
      def format_response(_req, _res)
        [200, { "content-type" => "application/json" }, ['{"text":"overridden"}']]
      end
    end
    @app.register_provider(override.new)
    res = post_echo(model: "echo-1", messages: [{ role: "user", content: "hi" }])
    assert_equal "overridden", JSON.parse(res.body)["text"]

    assert_raises(ArgumentError) { Cuecard::Recorder.new(max_requests: -1) }
    assert_equal 1, @app.recorder.where(model: :"echo-1").size
  end

  def test_provider_native_404_envelope
    app = Cuecard::App.new(delay: 0, log: nil)
    mock = Rack::MockRequest.new(Rack::Lint.new(app))
    res = mock.post("/v1/responses/unknown", input: "{}")
    assert_equal 404, res.status
    body = JSON.parse(res.body)
    assert_nil body["type"]
    assert_equal "not_found", body.dig("error", "code")
  end
end
