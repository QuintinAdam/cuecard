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
  end
end
