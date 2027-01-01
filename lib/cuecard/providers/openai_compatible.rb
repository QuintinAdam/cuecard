# frozen_string_literal: true

require_relative "openai"

module Cuecard
  module Providers
    class OpenAICompatible < OpenAI
      PREFIX_ENDPOINTS = {
        "/responses" => :responses,
        "/responses/input_tokens" => :responses_input_tokens,
        "/chat/completions" => :chat_completions,
        "/embeddings" => :embeddings,
        "/models" => :models
      }.freeze

      attr_reader :path_prefix

      def initialize(name: :openai_compatible, base_urls: ["https://api.openai.com/v1"], path_prefix: "/v1")
        super()
        @adapter_name = name.to_sym
        @adapter_base_urls = Array(base_urls)
        @path_prefix = normalize_prefix(path_prefix)
      end

      def name
        @adapter_name
      end

      def base_urls
        @adapter_base_urls
      end

      def endpoint_descriptions
        prefix = path_prefix
        [
          "POST #{prefix}/chat/completions",
          "POST #{prefix}/responses",
          "POST #{prefix}/responses/input_tokens",
          "POST #{prefix}/embeddings",
          "GET #{prefix}/models"
        ]
      end

      private

      def resolve_endpoint(path)
        prefix = path_prefix
        return super if prefix == "/v1"

        PREFIX_ENDPOINTS.each do |suffix, endpoint|
          return endpoint if path == "#{prefix}#{suffix}"
        end
        nil
      end

      def normalize_prefix(prefix)
        cleaned = prefix.to_s.sub(%r{/+\z}, "")
        return "" if cleaned.empty?

        cleaned.start_with?("/") ? cleaned : "/#{cleaned}"
      end
    end
  end
end
