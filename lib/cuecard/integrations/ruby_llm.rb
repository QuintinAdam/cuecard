# frozen_string_literal: true

module Cuecard
  module Integrations
    module RubyLLM
      DEFAULT_API_BASES = {
        anthropic: "https://api.anthropic.com",
        openai: "https://api.openai.com/v1",
        gemini: "https://generativelanguage.googleapis.com/v1beta"
      }.freeze

      class << self
        def base_urls(url: nil)
          return DEFAULT_API_BASES.dup if url.nil?

          base = url.to_s.strip.sub(%r{/+\z}, "")
          raise ArgumentError, "url must not be blank" if base.empty?

          {
            anthropic: base,
            openai: "#{base}/v1",
            gemini: "#{base}/v1beta"
          }
        end

        def configure!(url: nil, max_retries: 0, api_key: "cuecard-test-key",
                       model_registry_file: nil, openai_protocol: nil)
          require "ruby_llm"

          ::RubyLLM.configure do |config|
            apply(
              config,
              url: url,
              max_retries: max_retries,
              api_key: api_key,
              model_registry_file: model_registry_file,
              openai_protocol: openai_protocol
            )
          end
          ::RubyLLM.config
        end

        def context(url: nil, max_retries: 0, api_key: "cuecard-test-key",
                    model_registry_file: nil, openai_protocol: nil)
          require "ruby_llm"

          ::RubyLLM.context do |config|
            apply(
              config,
              url: url,
              max_retries: max_retries,
              api_key: api_key,
              model_registry_file: model_registry_file,
              openai_protocol: openai_protocol
            )
          end
        end

        private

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
