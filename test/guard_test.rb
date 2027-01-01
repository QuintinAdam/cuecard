# frozen_string_literal: true

require_relative "test_helper"
require "net/http"
require "open3"
require "uri"
require "webmock"
require "cuecard/guard"
require "cuecard/harness"

class GuardTest < Minitest::Test
  ENV_KEYS = %w[REAL_LLM REAL_ANTHROPIC REAL_OPENAI REAL_GEMINI REAL_CUSTOM].freeze

  def setup
    @saved_env = ENV_KEYS.to_h { |k| [k, ENV.fetch(k, nil)] }
    ENV_KEYS.each { |k| ENV.delete(k) }
    Cuecard::Guard.clear_custom_hosts!
    Cuecard::Guard.disable!
    WebMock.enable!
    WebMock.reset!
  end

  def teardown
    @saved_env.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
    Cuecard::Guard.clear_custom_hosts!
    Cuecard::Guard.disable!
    WebMock.reset!
    WebMock.disable_net_connect!
  end

  def test_default_blocked_hosts
    assert_equal "REAL_ANTHROPIC", Cuecard::Guard::BLOCKED_HOSTS["api.anthropic.com"]
    assert_equal "REAL_OPENAI", Cuecard::Guard::BLOCKED_HOSTS["api.openai.com"]
    assert_equal "REAL_GEMINI", Cuecard::Guard::BLOCKED_HOSTS["generativelanguage.googleapis.com"]
    assert Cuecard::Guard::BLOCKED_HOSTS.frozen?
  end

  def test_enable_disable_state
    refute_predicate Cuecard::Guard, :enabled?
    Cuecard::Guard.enable!
    assert Cuecard::Guard.enabled?
    Cuecard::Guard.disable!
    refute_predicate Cuecard::Guard, :enabled?
  end

  def test_check_skips_when_disabled
    assert Cuecard::Guard.check!("api.anthropic.com")
    assert Cuecard::Guard.check!("api.openai.com")
    assert Cuecard::Guard.check!("generativelanguage.googleapis.com")
  end

  def test_check_blocks_known_hosts_with_actionable_message
    Cuecard::Guard.enable!

    error = assert_raises(Cuecard::RealCallBlockedError) do
      Cuecard::Guard.check!("api.anthropic.com")
    end
    assert_includes error.message, "api.anthropic.com"
    assert_includes error.message, "REAL_LLM=1"
    assert_includes error.message, "REAL_ANTHROPIC=1"
    assert_includes error.message, "Cuecard"

    openai_error = assert_raises(Cuecard::RealCallBlockedError) do
      Cuecard::Guard.check!("API.OPENAI.COM")
    end
    assert_includes openai_error.message, "REAL_OPENAI=1"

    gemini_error = assert_raises(Cuecard::RealCallBlockedError) do
      Cuecard::Guard.check!("generativelanguage.googleapis.com")
    end
    assert_includes gemini_error.message, "REAL_GEMINI=1"
  end

  def test_check_allows_unlisted_hosts
    Cuecard::Guard.enable!

    assert Cuecard::Guard.check!("127.0.0.1")
    assert Cuecard::Guard.check!("localhost")
    assert Cuecard::Guard.check!("example.com")
    assert Cuecard::Guard.check!(nil)
  end

  def test_global_env_bypass
    Cuecard::Guard.enable!
    ENV["REAL_LLM"] = "1"

    assert Cuecard::Guard.check!("api.anthropic.com")
    assert Cuecard::Guard.check!("api.openai.com")
    assert Cuecard::Guard.check!("generativelanguage.googleapis.com")
  end

  def test_per_provider_env_bypass
    Cuecard::Guard.enable!
    ENV["REAL_ANTHROPIC"] = "1"

    assert Cuecard::Guard.check!("api.anthropic.com")
    assert_raises(Cuecard::RealCallBlockedError) { Cuecard::Guard.check!("api.openai.com") }
    assert_raises(Cuecard::RealCallBlockedError) { Cuecard::Guard.check!("generativelanguage.googleapis.com") }
  end

  def test_register_custom_host
    Cuecard::Guard.register_host("LLM.Internal.Example", "REAL_CUSTOM")
    Cuecard::Guard.enable!

    error = assert_raises(Cuecard::RealCallBlockedError) do
      Cuecard::Guard.check!("llm.internal.example")
    end
    assert_includes error.message, "REAL_CUSTOM=1"

    ENV["REAL_CUSTOM"] = "1"
    assert Cuecard::Guard.check!("llm.internal.example")
  end

  def test_net_http_connect_triggers_guard_before_opening_socket
    Cuecard::Guard.enable!
    WebMock.allow_net_connect!

    http = Net::HTTP.new("api.anthropic.com", 443)
    http.use_ssl = true

    error = assert_raises(Cuecard::RealCallBlockedError) do
      http.start { |h| h.get("/v1/messages") }
    end
    assert_includes error.message, "api.anthropic.com"
  end

  def test_webmock_to_rack_bypasses_guard
    Cuecard::Guard.enable!
    app = Cuecard::App.new(providers: [TestEchoProvider::Adapter.new], delay: 0, log: nil)
    WebMock.stub_request(:post, %r{\Ahttps://api\.anthropic\.com(?:/|\z)}).to_rack(app)

    response = Net::HTTP.post(
      URI("https://api.anthropic.com/health"),
      "{}",
      "content-type" => "application/json"
    )
    assert_equal "404", response.code
    assert_includes response.body, "Cuecard does not handle"
  end

  def test_trailing_dot_whitespace_ipaddr_and_env_precedence
    Cuecard::Guard.enable!
    assert_raises(Cuecard::RealCallBlockedError) { Cuecard::Guard.check!("api.anthropic.com.") }
    assert_raises(Cuecard::RealCallBlockedError) { Cuecard::Guard.check!(" api.openai.com ") }

    ENV["REAL_LLM"] = "1"
    ENV["REAL_ANTHROPIC"] = "0"
    assert_raises(Cuecard::RealCallBlockedError) { Cuecard::Guard.check!("api.anthropic.com") }
    assert Cuecard::Guard.check!("api.openai.com")

    Cuecard::Guard.with_disabled do
      refute_predicate Cuecard::Guard, :enabled?
      assert Cuecard::Guard.check!("api.anthropic.com")
    end
    assert Cuecard::Guard.enabled?

    WebMock.allow_net_connect!
    http = Net::HTTP.new("127.0.0.1", 443)
    http.ipaddr = "api.anthropic.com"
    assert_raises(Cuecard::RealCallBlockedError) { http.start { |h| h.get("/") } }
  end

  def test_standalone_require_works
    lib_dir = File.expand_path("../lib", __dir__)
    script = 'Cuecard::Guard.enable!; Cuecard::Guard.check!("api.anthropic.com")'
    _out, err, status = Open3.capture3(RbConfig.ruby, "-I#{lib_dir}", "-rcuecard/guard", "-e", script)
    refute_predicate status, :success?
    assert_includes err, "RealCallBlockedError"
  end
end
