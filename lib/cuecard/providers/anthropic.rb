# frozen_string_literal: true

require "json"
require_relative "base"

module Cuecard
  module Providers
    class Anthropic < Base
      DEFAULT_PATH_PATTERN = %r{\A(?:/v1)?/messages\z}
      COUNT_TOKENS_PATTERN = %r{\A(?:/v1)?/messages/count_tokens\z}
      MODELS_PATH_PATTERN = %r{\A(?:/v1)?/models\z}
      ERROR_TYPES = {
        401 => "authentication_error",
        402 => "billing_error",
        403 => "permission_error",
        404 => "not_found_error",
        413 => "request_too_large",
        429 => "rate_limit_error",
        500 => "api_error",
        502 => "api_error",
        503 => "api_error",
        504 => "timeout_error",
        529 => "overloaded_error"
      }.freeze
      DEFAULT_MODELS = %w[claude-sonnet-4-6 claude-opus-4-6 claude-haiku-4-5].freeze

      def name
        :anthropic
      end

      def base_urls
        ["https://api.anthropic.com"]
      end

      def match?(method, path)
        target = path.to_s
        return true if method == "POST" && (DEFAULT_PATH_PATTERN.match?(target) || COUNT_TOKENS_PATTERN.match?(target))

        method == "GET" && MODELS_PATH_PATTERN.match?(target)
      end

      def parse_request(env, body)
        path = env["PATH_INFO"].to_s
        endpoint = resolve_endpoint(path)
        messages = Array(body["messages"])
        schema, schema_name, json_mode = extract_structured_output(body)

        Cuecard::Request.new(
          provider: name,
          endpoint: endpoint,
          model: body["model"],
          system: extract_system(body["system"]),
          messages: messages,
          prompt_text: extract_prompt_text(messages),
          schema: schema,
          schema_name: schema_name,
          json_mode: json_mode,
          tools: extract_tools(body["tools"]),
          tool_choice: normalize_tool_choice(body["tool_choice"]),
          stream: endpoint == :messages && body["stream"] == true,
          images_count: count_blocks(messages, "image"),
          documents_count: count_blocks(messages, "document"),
          has_tool_results: has_tool_results?(messages),
          raw_body: body,
          headers: extract_headers(env),
          path: path,
          query: parse_query(env["QUERY_STRING"])
        )
      end

      def format_response(request, response)
        headers = { "request-id" => generate_id("req_cuecard") }
        headers.merge!(response.headers.transform_keys { |k| k.to_s.downcase })
        return format_count_tokens(request, headers) if request.endpoint == :count_tokens
        return format_models(headers) if request.endpoint == :models

        payload = {
          "id" => generate_id("msg_cuecard"),
          "type" => "message",
          "role" => "assistant",
          "model" => request.model,
          "content" => build_content_blocks(response),
          "stop_reason" => self.class.resolve_stop_reason(response),
          "stop_sequence" => nil,
          "usage" => self.class.build_usage(response.usage)
        }
        json_response(response.status, payload, headers)
      end

      def format_stream(request, response, delay: 0.0, chunk_count: 3)
        frames = StreamBuilder.new(request, response, chunk_count).frames
        headers = { "request-id" => generate_id("req_cuecard") }
        headers.merge!(response.headers.transform_keys { |k| k.to_s.downcase })
        sse_response(frames, delay: delay, headers: headers)
      end

      def format_error(status:, type:, message:, code: nil, retry_after: nil, request_id: nil)
        _ = code
        req_id = request_id || generate_id("req_cuecard")
        headers = { "request-id" => req_id }
        headers["retry-after"] = retry_after.to_s if retry_after

        body = {
          "type" => "error",
          "error" => { "type" => resolve_error_type(status, type), "message" => message.to_s },
          "request_id" => req_id
        }
        json_response(status.to_i, body, headers)
      end

      def fault_spec(fault)
        case fault[:kind]
        when :overload
          { status: 529, type: "overloaded_error", code: nil,
            message: fault[:message] || "Overloaded", retry_after: fault[:retry_after] }
        when :rate_limit
          { status: 429, type: "rate_limit_error", code: nil,
            message: fault[:message] || "Number of request tokens has exceeded your rate limit",
            retry_after: fault[:retry_after] || 2 }
        when :fail
          status = fault[:status] || 400
          { status: status, type: resolve_error_type(status, nil), code: nil,
            message: fault[:message] || "Injected failure", retry_after: nil }
        else
          status = fault[:status] || 400
          { status: status, type: fault[:type] || resolve_error_type(status, nil), code: fault[:code],
            message: fault[:message] || "Injected failure", retry_after: fault[:retry_after] }
        end
      end

      def endpoint_descriptions
        ["POST /v1/messages", "POST /v1/messages/count_tokens", "GET /v1/models"]
      end

      def self.resolve_stop_reason(response)
        response.stop_reason || (response.tool_call? ? "tool_use" : "end_turn")
      end

      def self.build_usage(usage)
        u = usage || {}
        {
          "input_tokens" => (u[:input_tokens] || u["input_tokens"] || 12).to_i,
          "output_tokens" => (u[:output_tokens] || u["output_tokens"] || 16).to_i,
          "cache_creation_input_tokens" => (u[:cache_creation_input_tokens] ||
                                            u["cache_creation_input_tokens"] || 0).to_i,
          "cache_read_input_tokens" => (u[:cache_read_input_tokens] || u["cache_read_input_tokens"] || 0).to_i
        }
      end

      def self.normalize_tool_call(call)
        args = call[:arguments] || call["arguments"] || call[:input] || call["input"] || {}
        {
          id: call[:id] || call["id"] || "toolu_cuecard_#{SecureRandom.hex(8)}",
          name: (call[:name] || call["name"]).to_s,
          arguments: Cuecard::Response.stringify_keys(args)
        }
      end

      class StreamBuilder
        def initialize(request, response, chunk_count)
          @request = request
          @response = response
          @chunk_count = chunk_count
          @msg_id = "msg_cuecard_#{SecureRandom.hex(8)}"
        end

        def frames
          usage = Anthropic.build_usage(@response.usage)
          stop_reason = Anthropic.resolve_stop_reason(@response)

          [
            message_start_frame(usage),
            *content_block_frames,
            message_delta_frame(stop_reason, usage),
            Cuecard::SSE.frame({ "type" => "message_stop" }, event: "message_stop")
          ]
        end

        private

        def content_block_frames
          return text_block_frames(0, @response.content_text) unless @response.tool_call?

          frames = []
          index = 0
          if @response.text && !@response.text.empty?
            frames.concat(text_block_frames(index, @response.text))
            index += 1
          end

          @response.tool_calls.each do |raw_call|
            frames.concat(tool_use_block_frames(index, Anthropic.normalize_tool_call(raw_call)))
            index += 1
          end
          frames
        end

        def text_block_frames(index, text)
          frames = [
            Cuecard::SSE.frame(
              { "type" => "content_block_start", "index" => index,
                "content_block" => { "type" => "text", "text" => "" } },
              event: "content_block_start"
            ),
            Cuecard::SSE.frame({ "type" => "ping" }, event: "ping")
          ]

          chunks = @response.chunks || Cuecard::SSE.split_chunks(text, count: @chunk_count)
          chunks.each do |chunk|
            frames << Cuecard::SSE.frame(
              { "type" => "content_block_delta", "index" => index,
                "delta" => { "type" => "text_delta", "text" => chunk } },
              event: "content_block_delta"
            )
          end

          frames << Cuecard::SSE.frame({ "type" => "content_block_stop", "index" => index },
                                       event: "content_block_stop")
          frames
        end

        def tool_use_block_frames(index, call)
          frames = [
            Cuecard::SSE.frame(
              {
                "type" => "content_block_start",
                "index" => index,
                "content_block" => { "type" => "tool_use", "id" => call[:id], "name" => call[:name], "input" => {} }
              },
              event: "content_block_start"
            ),
            Cuecard::SSE.frame({ "type" => "ping" }, event: "ping")
          ]

          json_str = JSON.generate(call[:arguments])
          Cuecard::SSE.split_chunks(json_str, count: @chunk_count).each do |chunk|
            frames << Cuecard::SSE.frame(
              { "type" => "content_block_delta", "index" => index,
                "delta" => { "type" => "input_json_delta", "partial_json" => chunk } },
              event: "content_block_delta"
            )
          end

          frames << Cuecard::SSE.frame({ "type" => "content_block_stop", "index" => index },
                                       event: "content_block_stop")
          frames
        end

        def message_start_frame(usage)
          Cuecard::SSE.frame(
            {
              "type" => "message_start",
              "message" => {
                "id" => @msg_id, "type" => "message", "role" => "assistant",
                "model" => @request.model, "content" => [],
                "stop_reason" => nil, "stop_sequence" => nil,
                "usage" => {
                  "input_tokens" => usage["input_tokens"],
                  "output_tokens" => 0,
                  "cache_creation_input_tokens" => usage["cache_creation_input_tokens"],
                  "cache_read_input_tokens" => usage["cache_read_input_tokens"]
                }
              }
            },
            event: "message_start"
          )
        end

        def message_delta_frame(stop_reason, usage)
          Cuecard::SSE.frame(
            {
              "type" => "message_delta",
              "delta" => { "stop_reason" => stop_reason, "stop_sequence" => nil },
              "usage" => {
                "output_tokens" => usage["output_tokens"],
                "cache_creation_input_tokens" => usage["cache_creation_input_tokens"],
                "cache_read_input_tokens" => usage["cache_read_input_tokens"]
              }
            },
            event: "message_delta"
          )
        end
      end

      private

      def resolve_endpoint(path)
        return :count_tokens if COUNT_TOKENS_PATTERN.match?(path)
        return :models if MODELS_PATH_PATTERN.match?(path)

        :messages
      end

      def format_count_tokens(request, headers)
        tokens = estimate_tokens(request.raw_body.slice("system", "messages", "tools"))
        json_response(200, { "input_tokens" => tokens }, headers)
      end

      def format_models(headers)
        data = DEFAULT_MODELS.map do |id|
          { "type" => "model", "id" => id, "display_name" => id, "created_at" => "2026-01-01T00:00:00Z" }
        end
        json_response(200, { "data" => data, "has_more" => false, "first_id" => data.first["id"],
                             "last_id" => data.last["id"] }, headers)
      end

      def extract_system(system)
        case system
        when String then system
        when Array
          parts = system.filter_map do |block|
            next block if block.is_a?(String)
            next block["text"] if block.is_a?(Hash) && block["text"].is_a?(String)
          end
          parts.empty? ? nil : parts.join("\n")
        end
      end

      def extract_prompt_text(messages)
        messages.filter_map do |msg|
          next unless msg.is_a?(Hash) && msg["role"] == "user"

          content = msg["content"]
          if content.is_a?(String)
            content
          elsif content.is_a?(Array)
            extract_text_from_blocks(content)
          end
        end.join("\n")
      end

      def extract_text_from_blocks(blocks)
        texts = blocks.filter_map do |block|
          next block if block.is_a?(String)
          next block["text"] if block.is_a?(Hash) && block["type"] == "text" && block["text"].is_a?(String)
        end
        texts.empty? ? nil : texts.join("\n")
      end

      def count_blocks(messages, block_type)
        messages.sum do |msg|
          next 0 unless msg.is_a?(Hash) && msg["content"].is_a?(Array)

          msg["content"].count { |block| block.is_a?(Hash) && block["type"] == block_type }
        end
      end

      def has_tool_results?(messages)
        messages.any? do |msg|
          msg.is_a?(Hash) && msg["content"].is_a?(Array) &&
            msg["content"].any? { |block| block.is_a?(Hash) && block["type"] == "tool_result" }
        end
      end

      def extract_structured_output(body)
        output_config = body["output_config"]
        config_format = output_config.is_a?(Hash) ? output_config["format"] : nil
        legacy_format = body["output_format"]
        format = config_format.is_a?(Hash) ? config_format : legacy_format
        return [nil, nil, false] unless format.is_a?(Hash)

        schema = format["schema"]
        [schema, format["name"], !schema.nil? || format["type"] == "json_schema"]
      end

      def extract_tools(tools)
        Array(tools).filter_map do |tool|
          next unless tool.is_a?(Hash) && tool["name"]

          server_tool = tool["input_schema"].nil? && tool["type"].is_a?(String) && tool["type"] != "custom"
          { name: tool["name"], description: tool["description"],
            input_schema: tool["input_schema"], server_tool: server_tool }
        end
      end

      def normalize_tool_choice(choice)
        return { mode: :auto, name: nil } unless choice.is_a?(Hash)

        case choice["type"]
        when "any" then { mode: :any, name: nil }
        when "none" then { mode: :none, name: nil }
        when "tool" then { mode: :tool, name: choice["name"] }
        else { mode: :auto, name: nil }
        end
      end

      def build_content_blocks(response)
        return [{ "type" => "text", "text" => response.content_text }] unless response.tool_call?

        blocks = []
        blocks << { "type" => "text", "text" => response.text } if response.text && !response.text.empty?
        response.tool_calls.each do |raw_call|
          call = self.class.normalize_tool_call(raw_call)
          blocks << { "type" => "tool_use", "id" => call[:id], "name" => call[:name], "input" => call[:arguments] }
        end
        blocks
      end

      def resolve_error_type(status, type)
        return type if type && !type.empty?

        ERROR_TYPES.fetch(status.to_i, "invalid_request_error")
      end
    end
  end
end
