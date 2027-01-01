# frozen_string_literal: true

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
require_relative "cuecard/app"

module Cuecard
  class << self
    def config
      @config ||= Configuration.new
    end

    def configure
      yield config if block_given?
      config
    end

    def reset_config!
      @config = Configuration.new
    end

    def providers
      config.providers
    end

    def register_provider(provider)
      config.providers.reject! { |existing| existing.name == provider.name }
      config.providers << provider
      provider
    end

    def load_config(path, app: nil)
      raise ConfigurationError, "Cuecard config file not found: #{path}" unless File.file?(path)

      target = app || Cuecard.default_app
      dsl = ConfigDSL.new(target)
      dsl.instance_eval(File.read(path), path, 1)
      target
    end

    def default_app
      @default_app ||= App.new
    end

    def text(content, **)
      Response.text(content, **)
    end

    def json(data, **)
      Response.json(data, **)
    end

    def tool_call(name, arguments = {}, id: nil, text: nil, **)
      Response.tool_call(name, arguments, id: id, text: text, **)
    end

    def tool_calls(calls, text: nil, **)
      Response.tool_calls(calls, text: text, **)
    end

    def error(status, message, type: nil, code: nil, retry_after: nil, headers: {})
      Response.error(status, message, type: type, code: code, retry_after: retry_after, headers: headers)
    end
  end

  class ConfigDSL
    def initialize(app)
      @app = app
    end

    def seed(value) = @app.config.seed = value
    def delay(value) = @app.config.delay = value.to_f
    def auto_call_tools(value) = @app.config.auto_call_tools = !!value
    def stream_chunks(value) = @app.config.stream_chunks = value.to_i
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
