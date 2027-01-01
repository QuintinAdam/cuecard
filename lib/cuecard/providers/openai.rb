# frozen_string_literal: true

require "base64"
require "json"
require_relative "base"
require_relative "openai_parser"

module Cuecard
  module Providers
    class OpenAI < Base
      RESPONSES_PATH_PATTERN = %r{\A(?:/v1)?/responses\z}
      RESPONSES_INPUT_TOKENS_PATTERN = %r{\A(?:/v1)?/responses/input_tokens\z}
      CHAT_COMPLETIONS_PATH_PATTERN = %r{\A(?:/v1)?/chat/completions\z}
      EMBEDDINGS_PATH_PATTERN = %r{\A(?:/v1)?/embeddings\z}
      MODELS_PATH_PATTERN = %r{\A(?:/v1)?/models\z}
      CHAT_TEXT_TYPES = %w[text].freeze
      CHAT_SYSTEM_ROLES = %w[system developer].freeze
      RESPONSES_TEXT_TYPES = %w[input_text text].freeze
      DEFAULT_MODELS = %w[gpt-5.4 gpt-5.4-mini gpt-4o gpt-4o-mini text-embedding-3-small].freeze

      def name
        :openai
      end

      def base_urls
        ["https://api.openai.com/v1"]
      end

      def match?(method, path)
        endpoint = resolve_endpoint(path.to_s)
        return false unless endpoint

        method == (endpoint == :models ? "GET" : "POST")
      end

      def parse_request(env, body)
        path = env["PATH_INFO"].to_s
        endpoint = resolve_endpoint(path) || :chat_completions
        attrs = parse_endpoint_body(endpoint, body)

        Cuecard::Request.new(
          provider: name,
          endpoint: endpoint,
          model: body["model"],
          stream: %i[responses chat_completions].include?(endpoint) && body["stream"] == true,
          raw_body: body,
          headers: extract_headers(env),
          path: path,
          query: parse_query(env["QUERY_STRING"]),
          **attrs
        )
      end

      def format_response(request, response)
        headers = { "x-request-id" => generate_id("req_cuecard") }
        headers.merge!(response.headers.transform_keys { |k| k.to_s.downcase })

        payload = build_endpoint_payload(request, response)
        json_response(response.status, payload, headers)
      end

      def format_stream(request, response, delay: 0.0, chunk_count: 3)
        frames = if request.endpoint == :responses
                   ResponsesStream.new(request, response, chunk_count).frames
                 else
                   ChatStream.new(request, response, chunk_count).frames
                 end
        headers = { "x-request-id" => generate_id("req_cuecard") }
        headers.merge!(response.headers.transform_keys { |k| k.to_s.downcase })
        sse_response(frames, delay: delay, headers: headers)
      end

      def format_error(status:, type:, message:, code: nil, retry_after: nil, request_id: nil)
        headers = { "x-request-id" => request_id || generate_id("req_cuecard") }
        headers["retry-after"] = retry_after.to_s if retry_after
        resolved_type = type && !type.empty? ? type : default_error_type(status)
        resolved_code = code || default_error_code(status)

        body = {
          "error" => {
            "message" => message.to_s,
            "type" => resolved_type,
            "param" => nil,
            "code" => resolved_code
          }
        }
        json_response(status.to_i, body, headers)
      end

      def fault_spec(fault)
        case fault[:kind]
        when :overload
          { status: 503, type: "server_error", code: "server_is_overloaded",
            message: fault[:message] || "Server overloaded", retry_after: fault[:retry_after] }
        when :rate_limit
          { status: 429, type: "rate_limit_error", code: "rate_limit_exceeded",
            message: fault[:message] || "Rate limit exceeded", retry_after: fault[:retry_after] || 2 }
        else
          super
        end
      end

      def endpoint_descriptions
        ["POST /v1/responses", "POST /v1/responses/input_tokens", "POST /v1/chat/completions",
         "POST /v1/embeddings", "GET /v1/models"]
      end

      module SharedHelpers
        module_function

        def normalize_tool_call(call)
          args = call[:arguments] || call["arguments"] || call[:input] || call["input"] || {}
          {
            id: call[:id] || call["id"] || "call_cuecard_#{SecureRandom.hex(6)}",
            name: (call[:name] || call["name"]).to_s,
            arguments: Cuecard::Response.stringify_keys(args)
          }
        end

        def usage_counts(usage)
          u = usage || {}
          input_tokens = (u[:input_tokens] || u["input_tokens"] || u[:prompt_tokens] || u["prompt_tokens"] || 12).to_i
          output_tokens = (u[:output_tokens] || u["output_tokens"] ||
                           u[:completion_tokens] || u["completion_tokens"] || 16).to_i
          [input_tokens, output_tokens]
        end

        def detail_token(usage, detail_group, key)
          u = usage || {}
          direct = u[key.to_sym] || u[key]
          return direct.to_i unless direct.nil?

          group = u[detail_group.to_sym] || u[detail_group]
          group.is_a?(Hash) ? (group[key.to_sym] || group[key] || 0).to_i : 0
        end

        def responses_usage(usage)
          input_tokens, output_tokens = usage_counts(usage)
          cached = detail_token(usage, "input_tokens_details", "cached_tokens")
          reasoning = detail_token(usage, "output_tokens_details", "reasoning_tokens")
          {
            "input_tokens" => input_tokens,
            "input_tokens_details" => { "cached_tokens" => cached },
            "output_tokens" => output_tokens,
            "output_tokens_details" => { "reasoning_tokens" => reasoning },
            "total_tokens" => input_tokens + output_tokens
          }
        end

        def chat_usage(usage)
          input_tokens, output_tokens = usage_counts(usage)
          base = {
            "prompt_tokens" => input_tokens,
            "completion_tokens" => output_tokens,
            "total_tokens" => input_tokens + output_tokens
          }
          cached = detail_token(usage, "prompt_tokens_details", "cached_tokens")
          reasoning = detail_token(usage, "completion_tokens_details", "reasoning_tokens")
          base["prompt_tokens_details"] = { "cached_tokens" => cached } if cached.positive?
          base["completion_tokens_details"] = { "reasoning_tokens" => reasoning } if reasoning.positive?
          base
        end

        def chat_finish_reason(response)
          raw = response.stop_reason&.to_s
          case raw
          when nil, "" then response.tool_call? ? "tool_calls" : "stop"
          when "end_turn" then "stop"
          when "max_tokens" then "length"
          when "tool_use" then "tool_calls"
          else raw
          end
        end

        def responses_status_and_details(response)
          raw = response.stop_reason&.to_s
          if %w[length max_tokens max_output_tokens].include?(raw)
            ["incomplete", { "reason" => "max_output_tokens" }]
          elsif raw == "content_filter"
            ["incomplete", { "reason" => "content_filter" }]
          else
            ["completed", nil]
          end
        end

        def echo_responses_options(request)
          raw = request.raw_body.is_a?(Hash) ? request.raw_body : {}
          {
            "text" => raw["text"].is_a?(Hash) ? raw["text"] : { "format" => { "type" => "text" } },
            "tool_choice" => raw["tool_choice"] || "auto",
            "tools" => raw["tools"].is_a?(Array) ? raw["tools"] : []
          }
        end

        def gen_id(prefix)
          "#{prefix}_#{SecureRandom.hex(8)}"
        end
      end

      class ResponsesStream
        def initialize(request, response, chunk_count)
          @request = request
          @response = response
          @chunk_count = chunk_count
          @seq = -1
          @resp_id = SharedHelpers.gen_id("resp_cuecard")
          @created_at = Time.now.to_i
          @completed_items = []
        end

        def frames
          out = [
            sse("response.created", "response" => base_response("in_progress", [])),
            sse("response.in_progress", "response" => base_response("in_progress", []))
          ]
          append_output_frames(out)
          usage = SharedHelpers.responses_usage(@response.usage)
          final_status, incomplete = SharedHelpers.responses_status_and_details(@response)
          done = base_response(final_status, @completed_items, usage: usage, incomplete_details: incomplete)
          event = final_status == "incomplete" ? "response.incomplete" : "response.completed"
          out << sse(event, "response" => done)
          out
        end

        private

        def append_output_frames(out)
          index = 0
          if @response.tool_call?
            if @response.text && !@response.text.empty?
              out.concat(message_frames(index, @response.text, @response.chunks))
              index += 1
            end
            @response.tool_calls.each do |raw_call|
              out.concat(function_call_frames(index, SharedHelpers.normalize_tool_call(raw_call)))
              index += 1
            end
          else
            out.concat(message_frames(index, @response.content_text, @response.chunks))
          end
        end

        def message_frames(output_index, text, explicit_chunks)
          item_id = SharedHelpers.gen_id("msg_cuecard")
          in_progress = { "id" => item_id, "type" => "message", "status" => "in_progress",
                          "role" => "assistant", "content" => [] }
          empty_part = { "type" => "output_text", "text" => "", "annotations" => [] }
          done_part = { "type" => "output_text", "text" => text, "annotations" => [] }
          completed = in_progress.merge("status" => "completed", "content" => [done_part])
          @completed_items << completed

          list = [
            sse("response.output_item.added", "output_index" => output_index, "item" => in_progress),
            sse("response.content_part.added", "item_id" => item_id, "output_index" => output_index,
                                               "content_index" => 0, "part" => empty_part)
          ]
          chunks = explicit_chunks || Cuecard::SSE.split_chunks(text, count: @chunk_count)
          chunks.each do |chunk|
            list << sse("response.output_text.delta", "item_id" => item_id, "output_index" => output_index,
                                                      "content_index" => 0, "delta" => chunk)
          end
          list << sse("response.output_text.done", "item_id" => item_id, "output_index" => output_index,
                                                   "content_index" => 0, "text" => text, "logprobs" => [])
          list << sse("response.content_part.done", "item_id" => item_id, "output_index" => output_index,
                                                    "content_index" => 0, "part" => done_part)
          list << sse("response.output_item.done", "output_index" => output_index, "item" => completed)
          list
        end

        def function_call_frames(output_index, call)
          item_id = SharedHelpers.gen_id("fc_cuecard")
          args_json = JSON.generate(call[:arguments])
          in_progress = { "id" => item_id, "type" => "function_call", "status" => "in_progress",
                          "call_id" => call[:id], "name" => call[:name], "arguments" => "" }
          completed = in_progress.merge("status" => "completed", "arguments" => args_json)
          @completed_items << completed

          list = [sse("response.output_item.added", "output_index" => output_index, "item" => in_progress)]
          Cuecard::SSE.split_chunks(args_json, count: @chunk_count).each do |chunk|
            list << sse("response.function_call_arguments.delta",
                        "item_id" => item_id, "output_index" => output_index, "delta" => chunk)
          end
          list << sse("response.function_call_arguments.done",
                      "item_id" => item_id, "output_index" => output_index, "arguments" => args_json)
          list << sse("response.output_item.done", "output_index" => output_index, "item" => completed)
          list
        end

        def base_response(status, output, usage: nil, incomplete_details: nil)
          SharedHelpers.echo_responses_options(@request).merge(
            "id" => @resp_id,
            "object" => "response",
            "created_at" => @created_at,
            "status" => status,
            "error" => nil,
            "incomplete_details" => incomplete_details,
            "instructions" => @request.system,
            "max_output_tokens" => nil,
            "model" => @request.model,
            "output" => output,
            "parallel_tool_calls" => true,
            "previous_response_id" => nil,
            "temperature" => 1.0,
            "top_p" => 1.0,
            "truncation" => "disabled",
            "usage" => usage,
            "metadata" => {}
          )
        end

        def sse(event, payload)
          @seq += 1
          Cuecard::SSE.frame({ "type" => event, "sequence_number" => @seq }.merge(payload), event: event)
        end
      end

      class ChatStream
        def initialize(request, response, chunk_count)
          @request = request
          @response = response
          @chunk_count = chunk_count
          @id = SharedHelpers.gen_id("chatcmpl-cuecard")
          @created = Time.now.to_i
        end

        def frames
          out = @response.tool_call? ? tool_call_frames : text_frames
          stream_opts = @request.raw_body.is_a?(Hash) ? @request.raw_body["stream_options"] : nil
          if stream_opts.is_a?(Hash) && stream_opts["include_usage"] == true
            out << chunk_frame([], usage: SharedHelpers.chat_usage(@response.usage))
          end
          out << Cuecard::SSE.frame("[DONE]")
          out
        end

        private

        def text_frames
          out = [delta_frame({ "role" => "assistant", "content" => "" })]
          chunks = @response.chunks || Cuecard::SSE.split_chunks(@response.content_text, count: @chunk_count)
          chunks.each { |chunk| out << delta_frame({ "content" => chunk }) }
          out << delta_frame({}, finish_reason: SharedHelpers.chat_finish_reason(@response))
          out
        end

        def tool_call_frames
          out = [delta_frame({ "role" => "assistant", "content" => @response.text ? "" : nil })]
          if @response.text && !@response.text.empty?
            chunks = @response.chunks || Cuecard::SSE.split_chunks(@response.text, count: @chunk_count)
            chunks.each { |chunk| out << delta_frame({ "content" => chunk }) }
          end

          @response.tool_calls.each_with_index do |raw_call, idx|
            call = SharedHelpers.normalize_tool_call(raw_call)
            out << delta_frame({
                                 "tool_calls" => [{
                                   "index" => idx, "id" => call[:id], "type" => "function",
                                   "function" => { "name" => call[:name], "arguments" => "" }
                                 }]
                               })
            args_json = JSON.generate(call[:arguments])
            Cuecard::SSE.split_chunks(args_json, count: @chunk_count).each do |frag|
              out << delta_frame({ "tool_calls" => [{ "index" => idx, "function" => { "arguments" => frag } }] })
            end
          end

          out << delta_frame({}, finish_reason: SharedHelpers.chat_finish_reason(@response))
          out
        end

        def delta_frame(delta, finish_reason: nil)
          chunk_frame([{ "index" => 0, "delta" => delta, "logprobs" => nil, "finish_reason" => finish_reason }])
        end

        def chunk_frame(choices, usage: nil)
          payload = {
            "id" => @id,
            "object" => "chat.completion.chunk",
            "created" => @created,
            "model" => @request.model,
            "system_fingerprint" => "fp_cuecard",
            "choices" => choices
          }
          payload["usage"] = usage if usage
          Cuecard::SSE.frame(payload)
        end
      end

      private

      def resolve_endpoint(path)
        return :responses if RESPONSES_PATH_PATTERN.match?(path)
        return :responses_input_tokens if RESPONSES_INPUT_TOKENS_PATTERN.match?(path)
        return :chat_completions if CHAT_COMPLETIONS_PATH_PATTERN.match?(path)
        return :embeddings if EMBEDDINGS_PATH_PATTERN.match?(path)
        return :models if MODELS_PATH_PATTERN.match?(path)

        nil
      end

      def parse_endpoint_body(endpoint, body)
        RequestParser.parse_endpoint_body(endpoint, body)
      end

      def build_endpoint_payload(request, response)
        case request.endpoint
        when :responses then build_responses_payload(request, response)
        when :responses_input_tokens then build_responses_input_tokens_payload(request)
        when :embeddings then build_embeddings_payload(request)
        when :models then build_models_payload
        else build_chat_payload(request, response)
        end
      end

      def build_embeddings_payload(request)
        body = request.raw_body
        inputs = normalize_embedding_inputs(body["input"])
        dimensions = (body["dimensions"] || 8).to_i
        base64_mode = body["encoding_format"] == "base64"
        data = inputs.each_with_index.map do |item, idx|
          vector = deterministic_vector(item, dimensions: dimensions)
          encoded = base64_mode ? Base64.strict_encode64(vector.pack("e*")) : vector
          { "object" => "embedding", "index" => idx, "embedding" => encoded }
        end
        tokens = inputs.sum { |item| estimate_tokens(item) }
        {
          "object" => "list",
          "data" => data,
          "model" => request.model,
          "usage" => { "prompt_tokens" => tokens, "total_tokens" => tokens }
        }
      end

      def normalize_embedding_inputs(raw_input)
        case raw_input
        when Array
          raw_input.first.is_a?(Array) ? raw_input.map { |arr| arr.join(",") } : raw_input.map(&:to_s)
        when nil then []
        else [raw_input.to_s]
        end
      end

      def build_responses_input_tokens_payload(request)
        { "object" => "response.input_tokens", "input_tokens" => estimate_tokens(request.raw_body) }
      end

      def build_models_payload
        data = DEFAULT_MODELS.map do |id|
          { "id" => id, "object" => "model", "created" => 1_767_225_600, "owned_by" => "cuecard" }
        end
        { "object" => "list", "data" => data }
      end

      def build_responses_payload(request, response)
        status, incomplete_details = SharedHelpers.responses_status_and_details(response)
        SharedHelpers.echo_responses_options(request).merge(
          "id" => generate_id("resp_cuecard"),
          "object" => "response",
          "created_at" => Time.now.to_i,
          "status" => status,
          "error" => nil,
          "incomplete_details" => incomplete_details,
          "instructions" => request.system,
          "max_output_tokens" => nil,
          "model" => request.model,
          "output" => build_responses_output(response),
          "parallel_tool_calls" => true,
          "previous_response_id" => nil,
          "temperature" => 1.0,
          "top_p" => 1.0,
          "truncation" => "disabled",
          "usage" => SharedHelpers.responses_usage(response.usage),
          "metadata" => {}
        )
      end

      def build_responses_output(response)
        items = []
        if !response.tool_call? || (response.text && !response.text.empty?)
          text = response.tool_call? ? response.text : response.content_text
          items << {
            "id" => generate_id("msg_cuecard"),
            "type" => "message",
            "status" => "completed",
            "role" => "assistant",
            "content" => [{ "type" => "output_text", "text" => text, "annotations" => [] }]
          }
        end
        return items unless response.tool_call?

        response.tool_calls.each do |raw_call|
          call = SharedHelpers.normalize_tool_call(raw_call)
          items << {
            "id" => generate_id("fc_cuecard"),
            "type" => "function_call",
            "status" => "completed",
            "call_id" => call[:id],
            "name" => call[:name],
            "arguments" => JSON.generate(call[:arguments])
          }
        end
        items
      end

      def build_chat_payload(request, response)
        message = {
          "role" => "assistant",
          "content" => response.tool_call? ? response.text : response.content_text,
          "refusal" => nil
        }
        message["tool_calls"] = build_chat_tool_calls(response.tool_calls) if response.tool_call?

        {
          "id" => generate_id("chatcmpl-cuecard"),
          "object" => "chat.completion",
          "created" => Time.now.to_i,
          "model" => request.model,
          "choices" => [{
            "index" => 0, "message" => message, "logprobs" => nil,
            "finish_reason" => SharedHelpers.chat_finish_reason(response)
          }],
          "usage" => SharedHelpers.chat_usage(response.usage),
          "system_fingerprint" => "fp_cuecard"
        }
      end

      def build_chat_tool_calls(raw_calls)
        raw_calls.map do |raw_call|
          call = SharedHelpers.normalize_tool_call(raw_call)
          {
            "id" => call[:id], "type" => "function",
            "function" => { "name" => call[:name], "arguments" => JSON.generate(call[:arguments]) }
          }
        end
      end
    end
  end
end
