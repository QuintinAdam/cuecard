# frozen_string_literal: true

require_relative "test_helper"
require "ruby_llm"
require "cuecard/integrations/ruby_llm"

class RubyLLMConfigTest < Minitest::Test
  CONFIG_ATTRS = %i[
    anthropic_api_base
    openai_api_base
    gemini_api_base
    anthropic_api_key
    openai_api_key
    gemini_api_key
    max_retries
    model_registry_file
    openai_protocol
  ].freeze

  def setup
    @saved = CONFIG_ATTRS.to_h do |attr|
      [attr, RubyLLM.config.respond_to?(attr) ? RubyLLM.config.public_send(attr) : nil]
    end
  end

  def teardown
    @saved.each do |attr, value|
      setter = "#{attr}="
      RubyLLM.config.public_send(setter, value) if RubyLLM.config.respond_to?(setter)
    end
  end

  def test_base_urls_default_in_process_mode
    bases = Cuecard::Integrations::RubyLLM.base_urls
    assert_equal "https://api.anthropic.com", bases[:anthropic]
    assert_equal "https://api.openai.com/v1", bases[:openai]
    assert_equal "https://generativelanguage.googleapis.com/v1beta", bases[:gemini]
  end

  def test_base_urls_http_mode_strips_trailing_slash
    bases = Cuecard::Integrations::RubyLLM.base_urls(url: "http://127.0.0.1:4700///")
    assert_equal "http://127.0.0.1:4700", bases[:anthropic]
    assert_equal "http://127.0.0.1:4700/v1", bases[:openai]
    assert_equal "http://127.0.0.1:4700/v1beta", bases[:gemini]

    from_v1 = Cuecard::Integrations::RubyLLM.base_urls(url: "http://127.0.0.1:4700/v1")
    assert_equal bases, from_v1

    from_v1beta = Cuecard::Integrations::RubyLLM.base_urls(url: "http://127.0.0.1:4700/v1beta/")
    assert_equal bases, from_v1beta
  end

  def test_base_urls_rejects_blank_url
    assert_raises(ArgumentError) { Cuecard::Integrations::RubyLLM.base_urls(url: "   ") }
  end

  def test_configure_in_process_mode
    Cuecard::Integrations::RubyLLM.configure!

    cfg = RubyLLM.config
    assert_equal "https://api.anthropic.com", cfg.anthropic_api_base
    assert_equal "https://api.openai.com/v1", cfg.openai_api_base
    assert_equal "https://generativelanguage.googleapis.com/v1beta", cfg.gemini_api_base
    assert_equal "cuecard-test-key", cfg.anthropic_api_key
    assert_equal "cuecard-test-key", cfg.openai_api_key
    assert_equal "cuecard-test-key", cfg.gemini_api_key
    assert_equal 0, cfg.max_retries
    assert_nil cfg.model_registry_file
  end

  def test_configure_http_mode_with_overrides
    Cuecard::Integrations::RubyLLM.configure!(
      url: "http://127.0.0.1:4710/",
      max_retries: 2,
      api_key: "custom-key",
      model_registry_file: "/tmp/models.json",
      openai_protocol: :chat_completions
    )

    cfg = RubyLLM.config
    assert_equal "http://127.0.0.1:4710", cfg.anthropic_api_base
    assert_equal "http://127.0.0.1:4710/v1", cfg.openai_api_base
    assert_equal "http://127.0.0.1:4710/v1beta", cfg.gemini_api_base
    assert_equal "custom-key", cfg.anthropic_api_key
    assert_equal "custom-key", cfg.openai_api_key
    assert_equal "custom-key", cfg.gemini_api_key
    assert_equal 2, cfg.max_retries
    assert_equal "/tmp/models.json", cfg.model_registry_file
    assert_equal :chat_completions, cfg.openai_protocol if cfg.respond_to?(:openai_protocol)
  end

  def test_configure_rejects_blank_api_key
    assert_raises(ArgumentError) { Cuecard::Integrations::RubyLLM.configure!(api_key: "") }
    assert_raises(ArgumentError) { Cuecard::Integrations::RubyLLM.configure!(api_key: "   ") }
  end

  def test_context_does_not_mutate_global_config
    before = %i[anthropic_api_base openai_api_base max_retries].to_h { |k| [k, RubyLLM.config.public_send(k)] }

    ctx = Cuecard::Integrations::RubyLLM.context(url: "http://127.0.0.1:4799", max_retries: 1)

    assert_instance_of RubyLLM::Context, ctx
    assert_equal "http://127.0.0.1:4799", ctx.config.anthropic_api_base
    assert_equal "http://127.0.0.1:4799/v1", ctx.config.openai_api_base
    assert_equal "http://127.0.0.1:4799/v1beta", ctx.config.gemini_api_base
    assert_equal "cuecard-test-key", ctx.config.gemini_api_key
    assert_equal 1, ctx.config.max_retries
    assert_nil ctx.config.model_registry_file

    before.each { |key, value| assert_equal_or_nil value, RubyLLM.config.public_send(key) }
  end

  def assert_equal_or_nil(expected, actual)
    expected.nil? ? assert_nil(actual) : assert_equal(expected, actual)
  end

  def test_openai_protocol_skipped_when_unsupported
    fake_config = Struct.new(
      :anthropic_api_base, :openai_api_base, :gemini_api_base,
      :anthropic_api_key, :openai_api_key, :gemini_api_key,
      :max_retries, :model_registry_file
    ).new

    Cuecard::Integrations::RubyLLM.send(
      :apply,
      fake_config,
      url: "http://127.0.0.1:4700",
      max_retries: 0,
      api_key: "key",
      model_registry_file: nil,
      openai_protocol: :chat_completions
    )

    assert_equal "http://127.0.0.1:4700/v1", fake_config.openai_api_base
  end
end
