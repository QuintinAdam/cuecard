# frozen_string_literal: true

module Cuecard
  module Providers
    class Gemini < Base
      module RequestParser
        module_function

        def extract_prompt_for(endpoint, body, contents)
          if endpoint == :embed_content && body["content"].is_a?(Hash)
            return extract_text_from_parts(body["content"]["parts"]).to_s
          end

          if endpoint == :batch_embed_contents
            return Array(body["requests"]).filter_map do |entry|
              next unless entry.is_a?(Hash) && entry["content"].is_a?(Hash)

              extract_text_from_parts(entry["content"]["parts"])
            end.join("\n")
          end

          extract_prompt_text(contents)
        end

        def extract_system(body)
          sys = body["systemInstruction"] || body["system_instruction"]
          return sys if sys.is_a?(String)
          return nil unless sys.is_a?(Hash)

          extract_text_from_parts(sys["parts"])
        end

        def extract_prompt_text(contents)
          contents.filter_map do |entry|
            next unless entry.is_a?(Hash) && (entry["role"].nil? || entry["role"] == "user")

            extract_text_from_parts(entry["parts"])
          end.join("\n")
        end

        def extract_text_from_parts(parts)
          return nil unless parts.is_a?(Array)

          texts = parts.filter_map do |part|
            part["text"] if part.is_a?(Hash) && part["text"].is_a?(String)
          end
          texts.empty? ? nil : texts.join("\n")
        end

        def count_media_parts(contents, kind:)
          contents.sum do |entry|
            next 0 unless entry.is_a?(Hash) && entry["parts"].is_a?(Array)

            entry["parts"].count { |part| media_part_kind(part) == kind }
          end
        end

        def media_part_kind(part)
          return nil unless part.is_a?(Hash)

          blob = part["inlineData"] || part["inline_data"] || part["fileData"] || part["file_data"]
          return nil unless blob.is_a?(Hash)

          mime = (blob["mimeType"] || blob["mime_type"]).to_s.downcase
          return :image if mime.start_with?("image/")
          return :document if mime.start_with?("application/pdf", "text/") || part.key?("fileData") ||
                              part.key?("file_data")

          :image
        end

        def has_tool_results?(contents)
          contents.any? do |entry|
            entry.is_a?(Hash) && entry["parts"].is_a?(Array) &&
              entry["parts"].any? { |p| p.is_a?(Hash) && (p.key?("functionResponse") || p.key?("function_response")) }
          end
        end

        def extract_schema_config(body)
          cfg = body["generationConfig"] || body["generation_config"]
          return [nil, false] unless cfg.is_a?(Hash)

          schema = cfg["responseJsonSchema"] || cfg["response_json_schema"] ||
                   cfg["responseSchema"] || cfg["response_schema"]
          mime = cfg["responseMimeType"] || cfg["response_mime_type"]
          [schema, !schema.nil? || mime == "application/json"]
        end

        def extract_tools(tools)
          Array(tools).flat_map do |entry|
            next [] unless entry.is_a?(Hash)

            decls = entry["functionDeclarations"] || entry["function_declarations"]
            Array(decls).filter_map do |decl|
              next unless decl.is_a?(Hash) && decl["name"]

              { name: decl["name"], description: decl["description"],
                input_schema: decl["parametersJsonSchema"] || decl["parameters_json_schema"] || decl["parameters"] }
            end
          end
        end

        def extract_tool_choice(body)
          tool_cfg = body["toolConfig"] || body["tool_config"]
          fn_cfg = tool_cfg["functionCallingConfig"] || tool_cfg["function_calling_config"] if tool_cfg.is_a?(Hash)
          return { mode: :auto, name: nil } unless fn_cfg.is_a?(Hash)

          mode = fn_cfg["mode"].to_s.upcase
          allowed = Array(fn_cfg["allowedFunctionNames"] || fn_cfg["allowed_function_names"])
          case mode
          when "ANY" then allowed.size == 1 ? { mode: :tool, name: allowed.first } : { mode: :any, name: nil }
          when "NONE" then { mode: :none, name: nil }
          when "VALIDATED" then { mode: :any, name: nil }
          else { mode: :auto, name: nil }
          end
        end
      end
    end
  end
end
