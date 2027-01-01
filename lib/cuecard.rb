# frozen_string_literal: true

require "monitor"
require_relative "cuecard/version"
require_relative "cuecard/errors"
require_relative "cuecard/configuration"
require_relative "cuecard/request"
require_relative "cuecard/response"
require_relative "cuecard/sse"
require_relative "cuecard/recorder"
require_relative "cuecard/schema_synthesizer"
require_relative "cuecard/responder_registry"
require_relative "cuecard/fault_injector"
require_relative "cuecard/providers/base"
require_relative "cuecard/providers/anthropic"
require_relative "cuecard/providers/openai"
require_relative "cuecard/providers/openai_compatible"
require_relative "cuecard/providers/gemini"

module Cuecard
  autoload :Minitest, "cuecard/minitest"
  autoload :RSpec, "cuecard/rspec"

  module Server
    autoload :Runner, "cuecard/server/runner"
    autoload :Simple, "cuecard/server/simple"
  end

  @state_monitor = Monitor.new

  class << self
    def config
      @state_monitor.synchronize { @config ||= build_default_configuration }
    end

    def configure
      @state_monitor.synchronize do
        yield config if block_given?
        config
      end
    end

    def reset_config!
      @state_monitor.synchronize { @config = build_default_configuration }
    end

    def providers
      @state_monitor.synchronize { config.providers.dup }
    end

    def register_provider(provider)
      @state_monitor.synchronize do
        config.providers.reject! { |existing| existing.name == provider.name }
        config.providers << provider
      end
      provider
    end

    def register_default_providers!(target_config = config)
      @state_monitor.synchronize do
        [
          Providers::Anthropic.new,
          Providers::OpenAI.new,
          Providers::Gemini.new
        ].each do |provider|
          target_config.providers.reject! { |existing| existing.name == provider.name }
          target_config.providers << provider
        end
        target_config.providers
      end
    end

    def reset_providers!
      @state_monitor.synchronize do
        config.providers.clear
        register_default_providers!(config)
      end
    end

    def load_config(path, app: nil)
      raise ConfigurationError, "Cuecard config file not found: #{path}" unless File.file?(path)

      target = app || Cuecard.default_app
      dsl = ConfigDSL.new(target)
      dsl.instance_eval(File.read(path), path, 1)
      target
    end

    def default_app
      @state_monitor.synchronize { @default_app ||= App.new }
    end

    def block_real_calls!
      Guard.enable!
    end

    def allow_real_calls!
      Guard.disable!
    end

    def configure_ruby_llm!(**)
      Integrations::RubyLLM.configure!(**)
    end

    def ruby_llm_context(**)
      Integrations::RubyLLM.context(**)
    end

    def text(content, **)
      Response.text(content, **)
    end

    def json(data, **)
      Response.json(data, **)
    end

    def tool_call(name, arguments = nil, id: nil, text: nil, **extra)
      Response.tool_call(name, arguments, id: id, text: text, **extra)
    end

    def tool_calls(calls, text: nil, **)
      Response.tool_calls(calls, text: text, **)
    end

    def error(status, message, **)
      Response.error(status, message, **)
    end

    private

    def build_default_configuration
      configuration = Configuration.new
      register_default_providers!(configuration)
      configuration
    end
  end

  class ConfigDSL
    def initialize(app)
      @app = app
    end

    def seed(value) = @app.config.seed = value

    def delay(value)
      num = Float(value)
      raise ArgumentError, "delay must be a finite non-negative number" unless num.finite? && num >= 0

      @app.config.delay = num
    end

    def auto_call_tools(value) = @app.config.auto_call_tools = value ? true : false

    def stream_chunks(value)
      count = value.to_i
      raise ArgumentError, "stream_chunks must be a positive Integer" unless count.positive?

      @app.config.stream_chunks = count
    end

    def prefer_examples(value) = @app.config.prefer_examples = value ? true : false
    def register_provider(provider) = @app.register_provider(provider)

    def on(...) = @app.responders.on(...)
    def on_schema(...) = @app.responders.on_schema(...)
    def on_tool(...) = @app.responders.on_tool(...)
    def on_prompt(...) = @app.responders.on_prompt(...)
    def on_model(...) = @app.responders.on_model(...)
    def on_provider(...) = @app.responders.on_provider(...)
    def on_request(...) = @app.responders.on_request(...)
  end
end

require_relative "cuecard/guard"
require_relative "cuecard/harness"
require_relative "cuecard/integrations/ruby_llm"
require_relative "cuecard/app"
require_relative "cuecard/railtie" if defined?(Rails::Railtie)
