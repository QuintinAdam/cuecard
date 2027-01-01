# frozen_string_literal: true

require "base64"
require "digest"
require "securerandom"
require "uri"

module Cuecard
  module Providers
    class Base
      def name
        raise NotImplementedError, "#{self.class} must implement #name"
      end

      def base_urls
        raise NotImplementedError, "#{self.class} must implement #base_urls"
      end

      def match?(_method, _path)
        raise NotImplementedError, "#{self.class} must implement #match?"
      end

      def parse_request(_env, _body_hash)
        raise NotImplementedError, "#{self.class} must implement #parse_request"
      end

      def format_response(_request, _response)
        raise NotImplementedError, "#{self.class} must implement #format_response"
      end

      def format_stream(_request, _response, delay: 0.0, chunk_count: 3)
        raise NotImplementedError, "#{self.class} must implement #format_stream"
      end

      def format_error(status:, type:, message:, code: nil, retry_after: nil, request_id: nil)
        raise NotImplementedError, "#{self.class} must implement #format_error"
      end

      def fault_spec(fault)
        case fault[:kind]
        when :overload
          { status: 503, type: "service_unavailable_error", code: "server_is_overloaded",
            message: fault[:message] || "Server overloaded", retry_after: fault[:retry_after] }
        when :rate_limit
          { status: 429, type: "rate_limit_error", code: "rate_limit_exceeded",
            message: fault[:message] || "Rate limit exceeded", retry_after: fault[:retry_after] || 2 }
        when :fail
          status = fault[:status] || 400
          { status: status, type: default_error_type(status), code: fault[:code] || default_error_code(status),
            message: fault[:message] || "Injected failure", retry_after: nil }
        else
          status = fault[:status] || 400
          { status: status, type: fault[:type] || default_error_type(status),
            code: fault[:code] || default_error_code(status),
            message: fault[:message] || "Injected failure", retry_after: fault[:retry_after] }
        end
      end

      def endpoint_descriptions
        []
      end

      protected

      def json_response(status, body, headers = {})
        merged = { "content-type" => "application/json" }.merge(headers)
        [status, merged, [JSON.generate(body)]]
      end

      def sse_response(frames, delay: 0.0, headers: {})
        merged = {
          "content-type" => "text/event-stream",
          "cache-control" => "no-cache"
        }.merge(headers)
        [200, merged, Cuecard::SSE::StreamBody.new(frames, delay: delay)]
      end

      def generate_id(prefix = "cuecard")
        "#{prefix}_#{SecureRandom.hex(8)}"
      end

      def extract_headers(env)
        env.each_with_object({}) do |(key, value), out|
          if key == "CONTENT_TYPE"
            out["content-type"] = value
          elsif key == "CONTENT_LENGTH"
            out["content-length"] = value
          elsif key.start_with?("HTTP_")
            out[key.delete_prefix("HTTP_").downcase.tr("_", "-")] = value
          end
        end
      end

      def parse_query(query_string)
        return {} if query_string.nil? || query_string.empty?

        URI.decode_www_form(query_string).to_h
      rescue ArgumentError
        {}
      end

      def stringify_keys(value)
        Cuecard::Response.stringify_keys(value)
      end

      def deterministic_vector(text, dimensions:)
        dims = dimensions.to_i.clamp(1, 4_096)
        seed = Digest::SHA256.hexdigest(text.to_s)[0, 16].to_i(16)
        rng = Random.new(seed)
        raw = Array.new(dims) { (rng.rand * 2.0) - 1.0 }
        norm = Math.sqrt(raw.sum { |v| v * v })
        norm = 1.0 if norm.zero?
        raw.map { |v| (v / norm).round(6) }
      end

      def default_error_type(status)
        case status.to_i
        when 401 then "authentication_error"
        when 403 then "permission_error"
        when 429 then "rate_limit_error"
        when 500, 502, 503, 504, 529 then "server_error"
        else "invalid_request_error"
        end
      end

      def default_error_code(status)
        case status.to_i
        when 401 then "invalid_api_key"
        when 404 then "not_found"
        when 429 then "rate_limit_exceeded"
        when 503 then "service_unavailable"
        when 529 then "overloaded_error"
        end
      end

      def estimate_tokens(value)
        text = value.is_a?(String) ? value : JSON.generate(value)
        [(text.length / 4.0).ceil, 1].max
      rescue JSON::GeneratorError
        1
      end
    end
  end
end
