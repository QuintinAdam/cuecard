# frozen_string_literal: true

require "monitor"

module Cuecard
  module Integrations
    module RubyLLM
      DEFAULT_API_BASES = {
        anthropic: "https://api.anthropic.com",
        openai: "https://api.openai.com/v1",
        gemini: "https://generativelanguage.googleapis.com/v1beta"
      }.freeze

      @config_monitor = Monitor.new

      class << self
        def base_urls(url: nil)
          return DEFAULT_API_BASES.dup if url.nil?

          base = normalize_origin_url(url)
          {
            anthropic: base,
            openai: "#{base}/v1",
            gemini: "#{base}/v1beta"
          }
        end

        def configure!(url: nil, max_retries: 0, api_key: nil,
                       model_registry_file: nil, openai_protocol: nil)
          require "ruby_llm"

          @config_monitor.synchronize do
            ::RubyLLM.configure do |config|
              apply(
                config,
                url: url,
                max_retries: max_retries,
                api_key: resolve_api_key(api_key),
                model_registry_file: model_registry_file,
                openai_protocol: openai_protocol
              )
            end
            ::RubyLLM.config
          end
        end

        def context(url: nil, max_retries: 0, api_key: nil,
                    model_registry_file: nil, openai_protocol: nil)
          require "ruby_llm"

          ::RubyLLM.context do |config|
            apply(
              config,
              url: url,
              max_retries: max_retries,
              api_key: resolve_api_key(api_key),
              model_registry_file: model_registry_file,
              openai_protocol: openai_protocol
            )
          end
        end

        private

        def normalize_origin_url(url)
          base = url.to_s.strip.sub(%r{/+\z}, "")
          raise ArgumentError, "url must not be blank" if base.empty?

          # Strip a single trailing /v1 or /v1beta so callers who copy OPENAI_BASE_URL or
          # GEMINI_API_BASE do not end up with double-prefixed /v1/v1 or /v1/v1beta URLs.
          base.sub(%r{/(?:v1beta|v1)\z}, "")
        end

        def resolve_api_key(api_key)
          return api_key unless api_key.nil?

          configured = defined?(Cuecard.config) ? Cuecard.config.api_key.to_s.strip : ""
          configured.empty? ? "cuecard-test-key" : configured
        end

        def apply(config, url:, max_retries:, api_key:, model_registry_file:, openai_protocol:)
          key = api_key.to_s.strip
          raise ArgumentError, "api_key must not be blank for RubyLLM" if key.empty?

          bases = base_urls(url: url)
          config.anthropic_api_base = bases[:anthropic]
          config.openai_api_base = bases[:openai]
          config.gemini_api_base = bases[:gemini]
          config.anthropic_api_key = key
          config.openai_api_key = key
          config.gemini_api_key = key
          config.max_retries = max_retries
          config.model_registry_file = model_registry_file
          config.openai_protocol = openai_protocol if !openai_protocol.nil? && config.respond_to?(:openai_protocol=)
          config
        end
      end
    end
  end
end
