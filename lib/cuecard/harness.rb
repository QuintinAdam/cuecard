# frozen_string_literal: true

require_relative "../cuecard" unless defined?(Cuecard) && Cuecard.respond_to?(:config)

module Cuecard
  class Harness
    DEFAULT_BASE_URLS = [
      "https://api.anthropic.com",
      "https://api.openai.com/v1",
      "https://generativelanguage.googleapis.com/v1beta"
    ].freeze

    attr_reader :app

    def initialize(
      app: nil,
      delay: Cuecard.config.delay,
      log: Cuecard.config.log,
      seed: Cuecard.config.seed,
      **
    )
      @app = app || App.new(delay: delay, log: log, seed: seed, **)
      @stubs = []
    end

    def mount!
      require_webmock!
      require "rack"
      unmount!
      WebMock.enable!

      @stubs = stubbed_base_urls.map do |url|
        pattern = %r{\A#{Regexp.escape(url)}(?:/|\z)}
        stub = WebMock.stub_request(:any, pattern)
        stub.to_rack(@app)
        stub
      end
      self
    end

    def unmount!
      require_webmock!

      registry = WebMock::StubRegistry.instance.request_stubs
      @stubs.each { |stub| WebMock.remove_request_stub(stub) if registry.include?(stub) }
      @stubs.clear
      self
    end

    def reset!(clear_global_responders: false)
      @app.reset!(clear_global_responders: clear_global_responders)
    end

    def requests
      @app.recorder.requests
    end

    def last_request
      @app.recorder.last_request
    end

    def where(provider: nil, model: nil, prompt: nil, tool: nil, endpoint: nil)
      @app.recorder.where(provider: provider, model: model, prompt: prompt, tool: tool, endpoint: endpoint)
    end

    def called_tools
      @app.recorder.called_tools
    end

    def tool_call_count(name)
      @app.recorder.tool_call_count(name)
    end

    def overload_next!(...)
      @app.faults.overload_next!(...)
    end

    def rate_limit_next!(...)
      @app.faults.rate_limit_next!(...)
    end

    def fail_next!(...)
      @app.faults.fail_next!(...)
    end

    def on(scoped: true, **, &)
      @app.responders.on(scoped: scoped, **, &)
    end

    def on_schema(scoped: true, **, &)
      @app.responders.on_schema(scoped: scoped, **, &)
    end

    def on_tool(tool_name, scoped: true, **, &)
      @app.responders.on_tool(tool_name, scoped: scoped, **, &)
    end

    def on_prompt(matcher, scoped: true, **, &)
      @app.responders.on_prompt(matcher, scoped: scoped, **, &)
    end

    def on_model(matcher, scoped: true, **, &)
      @app.responders.on_model(matcher, scoped: scoped, **, &)
    end

    def on_provider(provider, scoped: true, **, &)
      @app.responders.on_provider(provider, scoped: scoped, **, &)
    end

    def on_request(predicate = nil, scoped: true, **, &)
      @app.responders.on_request(predicate, scoped: scoped, **, &)
    end

    def format_requests(list = requests)
      return "(none)" if list.empty?

      list.map do |req|
        parts = ["#{req.provider}/#{req.model}", "endpoint=#{req.endpoint}"]
        parts << "tools=#{req.tool_names.join(",")}" unless req.tool_names.empty?
        parts << "prompt=#{req.prompt_text.inspect}" unless req.prompt_text.empty?
        parts.join(" ")
      end.join("; ")
    end

    private

    def require_webmock!
      require "webmock"
    rescue LoadError => e
      raise LoadError, "Cuecard::Harness requires the 'webmock' gem. Add `gem 'webmock'` to your test group. (#{e})"
    end

    def stubbed_base_urls
      urls = @app.providers.flat_map(&:base_urls)
      urls = DEFAULT_BASE_URLS if urls.empty?
      urls.map { |url| url.to_s.sub(%r{/+\z}, "") }.uniq
    end
  end
end
