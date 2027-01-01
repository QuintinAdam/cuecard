# frozen_string_literal: true

require_relative "test_helper"
require "net/http"
require "uri"
require "webmock"
require "cuecard/minitest"
require "cuecard/railtie"
require_relative "../lib/generators/cuecard/install/install_generator"

class MinitestIntegrationTest < Minitest::Test
  include Cuecard::Minitest

  def setup
    @saved_providers = Cuecard.config.providers.dup
    @saved_real_call_guard = Cuecard.config.real_call_guard
    Cuecard.register_provider(TestEchoProvider::Adapter.new)
    super
  end

  def teardown
    super
    Cuecard.config.providers.replace(@saved_providers)
    Cuecard.config.real_call_guard = @saved_real_call_guard
    Cuecard::Guard.disable!
    WebMock.reset!
  end

  def post_echo(model: "echo-1", prompt: "hello", tools: [], schema: nil, headers: {})
    payload = { "model" => model, "messages" => [{ "role" => "user", "content" => prompt }] }
    payload["tools"] = tools unless tools.empty?
    payload["schema"] = schema if schema

    uri = URI("https://echo.cuecard.test/v1/echo")
    req = Net::HTTP::Post.new(uri)
    req["content-type"] = "application/json"
    headers.each { |k, v| req[k] = v }
    req.body = JSON.generate(payload)

    Net::HTTP.start(uri.host, uri.port, use_ssl: true) { |http| http.request(req) }
  end

  def test_harness_mounts_webmock_and_enables_guard
    assert_instance_of Cuecard::Harness, cuecard
    assert Cuecard::Guard.enabled?

    res = post_echo(model: "echo-pro", prompt: "ping")
    assert_equal "200", res.code
    body = JSON.parse(res.body)
    assert_equal "echo-pro", body["model"]
    assert_includes body["text"], "echo-pro"
  end

  def echo_text(**)
    JSON.parse(post_echo(**).body)["text"]
  end

  def test_scoped_responders_reset
    cuecard.on_prompt(/urgent/i) { { status: "escalated" } }
    cuecard.on_schema(properties: %w[label]) { { label: "billing" } }
    cuecard.on_model(/fast/) { Cuecard.text("fast reply") }
    cuecard.on_provider(:echo) { Cuecard.text("provider fallback") }
    cuecard.on(prompt: /combo/) { Cuecard.text("combo hit") }
    cuecard.on_request(->(req) { req.prompt_text == "exact" }) { Cuecard.text("predicate hit") }

    assert_equal "predicate hit", echo_text(prompt: "exact")
    assert_equal "combo hit", echo_text(prompt: "combo call")
    assert_equal "provider fallback", echo_text(model: "std", prompt: "other")

    cuecard.reset!
    assert_empty cuecard.requests
    assert_equal 0, cuecard.app.responders.size
  end

  def test_llm_called_and_not_called_assertions
    post_echo(model: "echo-1", prompt: "alpha")
    post_echo(model: "echo-2", prompt: "combo call")
    post_echo(model: "std", prompt: "other")

    assert_llm_called
    assert_llm_called times: 3, provider: :echo
    assert_llm_called times: 1, prompt: /combo/, endpoint: :echo
    assert_llm_called times: 1, model: "std"
    assert_llm_not_called provider: :anthropic
    assert_llm_not_called prompt: /missing/
  end

  def test_global_responder_survives_reset
    cuecard.app.responders.on_prompt(/global/, scoped: false) { Cuecard.text("global hit") }
    cuecard.on_prompt(/global/) { Cuecard.text("scoped override") }

    assert_equal "scoped override", JSON.parse(post_echo(prompt: "global").body)["text"]
    cuecard.reset!
    assert_equal "global hit", JSON.parse(post_echo(prompt: "global").body)["text"]
  end

  def test_tool_responders_and_tool_assertions
    tools = [{ "name" => "lookup_order", "input_schema" => { "type" => "object" } }]
    cuecard.on_tool("lookup_order") { Cuecard.tool_call("lookup_order", { order_id: "ORD-7" }) }

    body = JSON.parse(post_echo(prompt: "check order", tools: tools).body)
    assert_equal "lookup_order", body["tool_calls"].first["name"]
    assert_equal({ "order_id" => "ORD-7" }, body["tool_calls"].first["arguments"])

    assert_llm_tool_called "lookup_order"
    assert_llm_tool_called "lookup_order", times: 1
    assert_equal ["lookup_order"], cuecard.called_tools
    assert_equal 1, cuecard.where(tool: "lookup_order").size
    assert_equal "lookup_order", cuecard.last_request.tool_names.first
  end

  def test_fault_injection_delegation
    cuecard.overload_next!(1)
    assert_equal "503", post_echo.code

    cuecard.rate_limit_next!(1, retry_after: 3)
    rl = post_echo
    assert_equal "429", rl.code
    assert_equal "3", rl["retry-after"]

    cuecard.fail_next!(400, "bad input")
    err = post_echo
    assert_equal "400", err.code
    assert_includes err.body, "bad input"
  end

  def test_assertion_failure_messages_are_crisp
    post_echo(model: "echo-1", prompt: "hello world")

    called_err = assert_raises(::Minitest::Assertion) do
      assert_llm_called times: 2, provider: :echo, model: /echo/
    end
    assert_includes called_err.message, "Expected 2 LLM request(s)"
    assert_includes called_err.message, "echo/echo-1"

    not_called_err = assert_raises(::Minitest::Assertion) do
      assert_llm_not_called provider: :echo
    end
    assert_includes not_called_err.message, "Expected no LLM requests"
    assert_includes not_called_err.message, "echo/echo-1"

    tool_err = assert_raises(::Minitest::Assertion) do
      assert_llm_tool_called "missing_tool"
    end
    assert_includes tool_err.message, "missing_tool"
    assert_includes tool_err.message, "Called tools: (none)"
  end

  def test_tool_assertion_requires_returned_tool_call_not_merely_offered
    tools = [{ "name" => "lookup_order", "input_schema" => { "type" => "object" } }]
    cuecard.on_prompt("plain") { Cuecard.text("No tool called") }
    post_echo(prompt: "plain", tools: tools)

    assert_raises(::Minitest::Assertion) { assert_llm_tool_called "lookup_order" }
    assert_empty cuecard.called_tools
    assert_equal 1, cuecard.where(tool: "lookup_order").size
  end

  def test_teardown_unmounts_stubs_and_restores_guard
    parent = Class.new do
      def setup; end
      def teardown; end
    end
    host = Class.new(parent) { include Cuecard::Minitest }.new
    Cuecard::Guard.disable!
    before_stubs = WebMock::StubRegistry.instance.request_stubs.size

    host.setup
    assert Cuecard::Guard.enabled?
    assert_operator WebMock::StubRegistry.instance.request_stubs.size, :>, before_stubs

    host.teardown
    refute_predicate Cuecard::Guard, :enabled?
    assert_equal before_stubs, WebMock::StubRegistry.instance.request_stubs.size
  end

  def test_harness_mounts_default_base_urls_when_providers_empty
    WebMock.reset!
    empty_app = Cuecard::App.new(providers: [], delay: 0, log: nil)
    harness = Cuecard::Harness.new(app: empty_app).mount!

    Cuecard::Harness::DEFAULT_BASE_URLS.each do |base_url|
      res = Net::HTTP.post(URI("#{base_url}/probe"), "{}", "content-type" => "application/json")
      assert_equal "404", res.code
      assert_includes res.body, "Cuecard does not handle"
    end

    harness.unmount!
  end

  def test_guard_not_enabled_when_config_false
    previous = Cuecard.config.real_call_guard
    Cuecard::Guard.disable!
    Cuecard.config.real_call_guard = false
    Cuecard::Minitest.instance_method(:setup).bind_call(self)

    refute_predicate Cuecard::Guard, :enabled?
  ensure
    Cuecard.config.real_call_guard = previous
  end
end
