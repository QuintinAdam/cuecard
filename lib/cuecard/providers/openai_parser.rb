# frozen_string_literal: true

require "base64"

module Cuecard
  module Providers
    class OpenAI < Base
      module RequestParser
        CHAT_TEXT_TYPES = %w[text].freeze
        CHAT_SYSTEM_ROLES = %w[system developer].freeze
        RESPONSES_TEXT_TYPES = %w[input_text text].freeze
        CHAT_TOOL_RESULT_ROLES = %w[tool function].freeze

        module_function

        def parse_endpoint_body(endpoint, body)
          case endpoint
          when :responses, :responses_input_tokens then parse_responses_body(body)
          when :embeddings then parse_embeddings_body(body)
          when :models then {}
          else parse_chat_body(body)
          end
        end

        def parse_embeddings_body(body)
          raw_input = body["input"]
          prompt = case raw_input
                   when String then raw_input
                   when Array then raw_input.join("\n")
                   else ""
                   end
          { prompt_text: prompt }
        end

        def parse_responses_body(body)
          input = body["input"]
          items = normalize_responses_input(input)
          schema, schema_name, json_mode = extract_responses_format(body)

          {
            system: extract_responses_system(body["instructions"], items),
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
            tools: extract_chat_tools(body),
            tool_choice: normalize_tool_choice(body["tool_choice"] || body["function_call"]),
            images_count: count_content_parts(messages, "image_url"),
            documents_count: count_content_parts(messages, "file"),
            has_tool_results: messages.any? { |msg| msg.is_a?(Hash) && CHAT_TOOL_RESULT_ROLES.include?(msg["role"]) }
          }
        end

        def normalize_responses_input(input)
          case input
          when String then [{ "role" => "user", "content" => input }]
          when Array then input
          else []
          end
        end

        def extract_responses_system(instructions, items)
          parts = []
          parts << instructions if instructions.is_a?(String) && !instructions.empty?
          items.each do |item|
            next unless item.is_a?(Hash) && CHAT_SYSTEM_ROLES.include?(item["role"])

            text = extract_text_from_content(item["content"], RESPONSES_TEXT_TYPES)
            parts << text if text
          end
          parts.empty? ? nil : parts.join("\n")
        end

        def extract_responses_prompt(input, items)
          return input if input.is_a?(String)

          items.filter_map do |item|
            next unless item.is_a?(Hash) && item["role"] == "user"

            extract_text_from_content(item["content"], RESPONSES_TEXT_TYPES)
          end.join("\n")
        end

        def extract_chat_system(messages)
          parts = messages.filter_map do |m|
            next unless m.is_a?(Hash) && CHAT_SYSTEM_ROLES.include?(m["role"])

            extract_text_from_content(m["content"], CHAT_TEXT_TYPES)
          end
          parts.empty? ? nil : parts.join("\n")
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
            nested = content.is_a?(Array) ? content.count { |p| p.is_a?(Hash) && p["type"] == part_type } : 0
            top + nested
          end
        end

        def extract_responses_format(body)
          text = body["text"]
          fmt = text.is_a?(Hash) ? text["format"] : nil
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

        def extract_chat_tools(body)
          nested = extract_nested_tools(body["tools"])
          return nested unless nested.empty?

          extract_flat_tools(body["functions"])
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
          return { mode: :auto, name: nil } unless choice.is_a?(Hash)

          if choice["type"] == "function"
            fn = choice["function"]
            fn_name = fn.is_a?(Hash) ? fn["name"] : nil
            return { mode: :tool, name: choice["name"] || fn_name }
          end
          return { mode: :tool, name: choice["name"] } if choice["name"].is_a?(String)

          { mode: :auto, name: nil }
        end
      end
    end
  end
end
