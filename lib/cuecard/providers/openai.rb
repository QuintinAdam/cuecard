# frozen_string_literal: true

require "json"
require_relative "base"

module Cuecard
  module Providers
    class OpenAI < Base
      RESPONSES_PATH_PATTERN = %r{\A(?:/v1)?/responses\z}
      CHAT_COMPLETIONS_PATH_PATTERN = %r{\A(?:/v1)?/chat/completions\z}
      CHAT_TEXT_TYPES = %w[text].freeze
      CHAT_SYSTEM_ROLES = %w[system developer].freeze
      RESPONSES_TEXT_TYPES = %w[input_text text].freeze

      def name
        :openai
      end

      def base_urls
        ["https://api.openai.com/v1"]
      end

      def match?(method, path)
        method == "POST" && !resolve_endpoint(path.to_s).nil?
      end

      def parse_request(env, body)
        path = env["PATH_INFO"].to_s
        endpoint = resolve_endpoint(path) || :chat_completions
        attrs = endpoint == :responses ? parse_responses_body(body) : parse_chat_body(body)

        Cuecard::Request.new(
          provider: name,
          endpoint: endpoint,
          model: body["model"],
          stream: body["stream"] == true,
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

        payload = if request.endpoint == :responses
                    build_responses_payload(request, response)
                  else
                    build_chat_payload(request, response)
                  end
        json_response(response.status, payload, headers)
      end

      def format_stream(request, response, delay: 0.0, chunk_count: 3)
        frames = if request.endpoint == :responses
                   ResponsesStream.new(request, response, chunk_count).frames
                 else
                   ChatStream.new(request, response, chunk_count).frames
                 end
        sse_response(frames, delay: delay, headers: { "x-request-id" => generate_id("req_cuecard") })
      end

      def format_error(status:, type:, message:, code: nil, retry_after: nil, request_id: nil)
        headers = { "x-request-id" => request_id || generate_id("req_cuecard") }
        headers["retry-after"] = retry_after.to_s if retry_after

        body = {
          "error" => {
            "message" => message.to_s,
            "type" => type || "invalid_request_error",
            "param" => nil,
            "code" => code
          }
        }
        json_response(status.to_i, body, headers)
      end

      def endpoint_descriptions
        ["POST /v1/responses", "POST /v1/chat/completions"]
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

        def responses_usage(usage)
          input_tokens, output_tokens = usage_counts(usage)
          {
            "input_tokens" => input_tokens,
            "input_tokens_details" => { "cached_tokens" => 0 },
            "output_tokens" => output_tokens,
            "output_tokens_details" => { "reasoning_tokens" => 0 },
            "total_tokens" => input_tokens + output_tokens
          }
        end

        def chat_usage(usage)
          input_tokens, output_tokens = usage_counts(usage)
          {
            "prompt_tokens" => input_tokens,
            "completion_tokens" => output_tokens,
            "total_tokens" => input_tokens + output_tokens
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

          usage = SharedHelpers.responses_usage(@response.usage)
          out << sse("response.completed", "response" => base_response("completed", @completed_items, usage: usage))
          out
        end

        private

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
                                                   "content_index" => 0, "text" => text)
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
                      "item_id" => item_id, "output_index" => output_index,
                      "name" => call[:name], "arguments" => args_json)
          list << sse("response.output_item.done", "output_index" => output_index, "item" => completed)
          list
        end

        def base_response(status, output, usage: nil)
          {
            "id" => @resp_id,
            "object" => "response",
            "created_at" => @created_at,
            "status" => status,
            "error" => nil,
            "incomplete_details" => nil,
            "instructions" => @request.system,
            "max_output_tokens" => nil,
            "model" => @request.model,
            "output" => output,
            "parallel_tool_calls" => true,
            "previous_response_id" => nil,
            "temperature" => 1.0,
            "text" => { "format" => { "type" => "text" } },
            "tool_choice" => "auto",
            "tools" => [],
            "top_p" => 1.0,
            "truncation" => "disabled",
            "usage" => usage,
            "metadata" => {}
          }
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
          if @request.raw_body.dig("stream_options", "include_usage") == true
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
          out << delta_frame({}, finish_reason: "stop")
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

          out << delta_frame({}, finish_reason: "tool_calls")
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
        return :chat_completions if CHAT_COMPLETIONS_PATH_PATTERN.match?(path)

        nil
      end

      def parse_responses_body(body)
        input = body["input"]
        items = normalize_responses_input(input)
        schema, schema_name, json_mode = extract_responses_format(body)

        {
          system: body["instructions"],
          messages: items,
          prompt_text: extract_responses_prompt(input, items),
          schema: schema,
          schema_name: schema_name,
          json_mode: json_mode,
          tools: extract_flat_tools(body["tools"]),
          tool_choice: normalize_tool_choice(body["tool_choice"]),
          images_count: count_content_parts(items, "input_image", include_top_level: true),
          documents_count: count_content_parts(items, "input_file", include_top_level: true),
          has_tool_results: items.any? { |item| item.is_a?(Hash) && item["type"] == "function_call_output" }
        }
      end

      def parse_chat_body(body)
        messages = Array(body["messages"])
        schema, schema_name, json_mode = extract_chat_format(body)

        {
          system: extract_chat_system(messages),
          messages: messages,
          prompt_text: extract_chat_prompt(messages),
          schema: schema,
          schema_name: schema_name,
          json_mode: json_mode,
          tools: extract_nested_tools(body["tools"]),
          tool_choice: normalize_tool_choice(body["tool_choice"]),
          images_count: count_content_parts(messages, "image_url"),
          documents_count: count_content_parts(messages, "file"),
          has_tool_results: messages.any? { |msg| msg.is_a?(Hash) && msg["role"] == "tool" }
        }
      end

      def normalize_responses_input(input)
        case input
        when String then [{ "role" => "user", "content" => input }]
        when Array then input
        else []
        end
      end

      def extract_responses_prompt(input, items)
        return input if input.is_a?(String)

        items.filter_map do |item|
          next unless item.is_a?(Hash)
          next unless item["role"] == "user"

          extract_text_from_content(item["content"], RESPONSES_TEXT_TYPES)
        end.join("\n")
      end

      def extract_chat_system(messages)
        msg = messages.find { |m| m.is_a?(Hash) && CHAT_SYSTEM_ROLES.include?(m["role"]) }
        return nil unless msg

        extract_text_from_content(msg["content"], CHAT_TEXT_TYPES)
      end

      def extract_chat_prompt(messages)
        messages.filter_map do |msg|
          next unless msg.is_a?(Hash) && msg["role"] == "user"

          extract_text_from_content(msg["content"], CHAT_TEXT_TYPES)
        end.join("\n")
      end

      def extract_text_from_content(content, text_types)
        return content if content.is_a?(String)
        return nil unless content.is_a?(Array)

        texts = content.filter_map do |part|
          next part if part.is_a?(String)
          next part["text"] if part.is_a?(Hash) && text_types.include?(part["type"]) && part["text"].is_a?(String)
        end
        texts.empty? ? nil : texts.join("\n")
      end

      def count_content_parts(items, part_type, include_top_level: false)
        items.sum do |item|
          next 0 unless item.is_a?(Hash)

          top = include_top_level && item["type"] == part_type ? 1 : 0
          content = item["content"]
          nested = if content.is_a?(Array)
                     content.count { |part| part.is_a?(Hash) && part["type"] == part_type }
                   else
                     0
                   end
          top + nested
        end
      end

      def extract_responses_format(body)
        fmt = body.dig("text", "format")
        return [nil, nil, false] unless fmt.is_a?(Hash)

        type = fmt["type"]
        schema = type == "json_schema" ? fmt["schema"] : nil
        schema_name = type == "json_schema" ? fmt["name"] : nil
        [schema, schema_name, %w[json_object json_schema].include?(type)]
      end

      def extract_chat_format(body)
        rf = body["response_format"]
        return [nil, nil, false] unless rf.is_a?(Hash)

        type = rf["type"]
        json_schema = rf["json_schema"].is_a?(Hash) ? rf["json_schema"] : {}
        schema = type == "json_schema" ? json_schema["schema"] : nil
        schema_name = type == "json_schema" ? json_schema["name"] : nil
        [schema, schema_name, %w[json_object json_schema].include?(type)]
      end

      def extract_flat_tools(tools)
        Array(tools).filter_map do |tool|
          next unless tool.is_a?(Hash) && tool["name"]

          { name: tool["name"], description: tool["description"], input_schema: tool["parameters"] }
        end
      end

      def extract_nested_tools(tools)
        Array(tools).filter_map do |tool|
          fn = tool.is_a?(Hash) ? tool["function"] : nil
          next unless fn.is_a?(Hash) && fn["name"]

          { name: fn["name"], description: fn["description"], input_schema: fn["parameters"] }
        end
      end

      def normalize_tool_choice(choice)
        return { mode: choice.to_sym, name: nil } if %w[required none].include?(choice)
        if choice.is_a?(Hash) && choice["type"] == "function"
          return { mode: :tool, name: choice["name"] || choice.dig("function", "name") }
        end

        { mode: :auto, name: nil }
      end

      def build_responses_payload(request, response)
        output = build_responses_output(response)
        {
          "id" => generate_id("resp_cuecard"),
          "object" => "response",
          "created_at" => Time.now.to_i,
          "status" => "completed",
          "error" => nil,
          "incomplete_details" => nil,
          "instructions" => request.system,
          "max_output_tokens" => nil,
          "model" => request.model,
          "output" => output,
          "parallel_tool_calls" => true,
          "previous_response_id" => nil,
          "temperature" => 1.0,
          "text" => { "format" => { "type" => "text" } },
          "tool_choice" => "auto",
          "tools" => [],
          "top_p" => 1.0,
          "truncation" => "disabled",
          "usage" => SharedHelpers.responses_usage(response.usage),
          "metadata" => {}
        }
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

        if response.tool_call?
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
            "finish_reason" => response.tool_call? ? "tool_calls" : "stop"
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
