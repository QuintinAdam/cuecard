# frozen_string_literal: true

require "json"
require_relative "base"

module Cuecard
  module Providers
    class Gemini < Base
      PATH_PATTERN = %r{\A(?:/v1beta|/v1)?/models/([^/:]+):(streamGenerateContent|generateContent)\z}

      GRPC_STATUS_BY_HTTP = {
        400 => "INVALID_ARGUMENT",
        401 => "UNAUTHENTICATED",
        403 => "PERMISSION_DENIED",
        404 => "NOT_FOUND",
        429 => "RESOURCE_EXHAUSTED",
        500 => "INTERNAL",
        503 => "UNAVAILABLE",
        504 => "DEADLINE_EXCEEDED"
      }.freeze

      def name
        :gemini
      end

      def base_urls
        ["https://generativelanguage.googleapis.com/v1beta"]
      end

      def match?(method, path)
        method == "POST" && PATH_PATTERN.match?(path.to_s)
      end

      def parse_request(env, body)
        path = env["PATH_INFO"].to_s
        match = PATH_PATTERN.match(path)
        model = match ? match[1] : ""
        stream = match ? match[2] == "streamGenerateContent" : false
        contents = Array(body["contents"])
        schema, json_mode = extract_schema_config(body)

        Cuecard::Request.new(
          provider: name,
          endpoint: stream ? :stream_generate_content : :generate_content,
          model: model,
          system: extract_system(body),
          messages: contents,
          prompt_text: extract_prompt_text(contents),
          schema: schema,
          json_mode: json_mode,
          tools: extract_tools(body["tools"]),
          tool_choice: extract_tool_choice(body),
          stream: stream,
          images_count: count_parts(contents, "inlineData", "inline_data"),
          has_tool_results: has_tool_results?(contents),
          raw_body: body,
          headers: extract_headers(env),
          path: path,
          query: parse_query(env["QUERY_STRING"])
        )
      end

      def format_response(request, response)
        parts = build_parts(response)
        payload = generate_content_payload(
          request.model,
          parts,
          finish_reason: "STOP",
          usage: build_usage(response.usage),
          response_id: generate_id("resp_cuecard")
        )
        headers = response.headers.transform_keys { |k| k.to_s.downcase }
        json_response(response.status, payload, headers)
      end

      def format_stream(request, response, delay: 0.0, chunk_count: 3)
        chunks = build_stream_chunks(request.model, response, chunk_count)

        if request.query["alt"] == "sse"
          frames = chunks.map { |chunk| Cuecard::SSE.frame(chunk) }
          sse_response(frames, delay: delay)
        else
          sleep(delay) if delay.to_f.positive?
          [200, { "content-type" => "application/json; charset=UTF-8" }, [JSON.generate(chunks)]]
        end
      end

      def format_error(status:, type:, message:, code: nil, retry_after: nil, request_id: nil)
        _ = code
        http_status = status.to_i
        grpc_status = resolve_grpc_status(http_status, type)
        error_body = {
          "code" => http_status,
          "message" => message.to_s,
          "status" => grpc_status
        }
        if retry_after
          error_body["details"] = [
            {
              "@type" => "type.googleapis.com/google.rpc.RetryInfo",
              "retryDelay" => format_retry_delay(retry_after)
            }
          ]
        end

        headers = {}
        headers["retry-after"] = retry_after.to_s if retry_after
        headers["x-request-id"] = request_id if request_id
        json_response(http_status, { "error" => error_body }, headers)
      end

      def fault_spec(fault)
        case fault[:kind]
        when :overload
          { status: 503, type: "UNAVAILABLE", code: "UNAVAILABLE",
            message: fault[:message] || "The service is currently unavailable.", retry_after: fault[:retry_after] }
        when :rate_limit
          { status: 429, type: "RESOURCE_EXHAUSTED", code: "RESOURCE_EXHAUSTED",
            message: fault[:message] || "You exceeded your current quota.", retry_after: fault[:retry_after] || 2 }
        when :fail
          status = fault[:status] || 400
          grpc = GRPC_STATUS_BY_HTTP.fetch(status, "INVALID_ARGUMENT")
          { status: status, type: grpc, code: grpc,
            message: fault[:message] || "Request contains an invalid argument.", retry_after: nil }
        else
          status = fault[:status] || 400
          grpc = resolve_grpc_status(status, fault[:type])
          { status: status, type: grpc, code: fault[:code] || grpc,
            message: fault[:message] || "Injected failure", retry_after: fault[:retry_after] }
        end
      end

      def endpoint_descriptions
        [
          "POST /v1beta/models/:model:generateContent",
          "POST /v1beta/models/:model:streamGenerateContent"
        ]
      end

      private

      def extract_system(body)
        sys = body["systemInstruction"] || body["system_instruction"]
        return sys if sys.is_a?(String)
        return nil unless sys.is_a?(Hash)

        extract_text_from_parts(sys["parts"])
      end

      def extract_prompt_text(contents)
        contents.filter_map do |entry|
          next unless entry.is_a?(Hash)

          role = entry["role"]
          next unless role.nil? || role == "user"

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

      def count_parts(contents, *keys)
        contents.sum do |entry|
          next 0 unless entry.is_a?(Hash) && entry["parts"].is_a?(Array)

          entry["parts"].count { |part| part.is_a?(Hash) && keys.any? { |k| part.key?(k) } }
        end
      end

      def has_tool_results?(contents)
        count_parts(contents, "functionResponse", "function_response").positive?
      end

      def extract_schema_config(body)
        cfg = body["generationConfig"] || body["generation_config"]
        return [nil, false] unless cfg.is_a?(Hash)

        schema = cfg["responseJsonSchema"] || cfg["response_json_schema"] ||
                 cfg["responseSchema"] || cfg["response_schema"]
        mime = cfg["responseMimeType"] || cfg["response_mime_type"]
        json_mode = !schema.nil? || mime == "application/json"
        [schema, json_mode]
      end

      def extract_tools(tools)
        Array(tools).flat_map do |entry|
          next [] unless entry.is_a?(Hash)

          decls = entry["functionDeclarations"] || entry["function_declarations"]
          Array(decls).filter_map do |decl|
            next unless decl.is_a?(Hash) && decl["name"]

            {
              name: decl["name"],
              description: decl["description"],
              input_schema: decl["parametersJsonSchema"] || decl["parameters_json_schema"] || decl["parameters"]
            }
          end
        end
      end

      def extract_tool_choice(body)
        tool_cfg = body["toolConfig"] || body["tool_config"]
        fn_cfg = tool_cfg.is_a?(Hash) ? (tool_cfg["functionCallingConfig"] || tool_cfg["function_calling_config"]) : nil
        return { mode: :auto, name: nil } unless fn_cfg.is_a?(Hash)

        mode = fn_cfg["mode"].to_s.upcase
        allowed = Array(fn_cfg["allowedFunctionNames"] || fn_cfg["allowed_function_names"])

        case mode
        when "ANY"
          allowed.size == 1 ? { mode: :tool, name: allowed.first } : { mode: :any, name: nil }
        when "NONE"
          { mode: :none, name: nil }
        when "VALIDATED"
          { mode: :any, name: nil }
        else
          { mode: :auto, name: nil }
        end
      end

      def build_parts(response)
        if response.tool_call?
          parts = []
          parts << { "text" => response.text } if response.text && !response.text.empty?
          response.tool_calls.each do |raw_call|
            call = normalize_tool_call(raw_call)
            parts << { "functionCall" => { "name" => call[:name], "args" => call[:arguments] } }
          end
          parts
        else
          [{ "text" => response.content_text }]
        end
      end

      def build_stream_chunks(model, response, chunk_count)
        resp_id = generate_id("resp_cuecard")
        usage = build_usage(response.usage)
        part_groups = stream_part_groups(response, chunk_count)

        part_groups.each_with_index.map do |parts, idx|
          last = idx == part_groups.size - 1
          generate_content_payload(
            model,
            parts,
            finish_reason: last ? "STOP" : nil,
            usage: last ? usage : nil,
            response_id: resp_id
          )
        end
      end

      def stream_part_groups(response, chunk_count)
        if response.tool_call?
          groups = []
          groups << [{ "text" => response.text }] if response.text && !response.text.empty?
          response.tool_calls.each do |raw_call|
            call = normalize_tool_call(raw_call)
            groups << [{ "functionCall" => { "name" => call[:name], "args" => call[:arguments] } }]
          end
          groups
        else
          chunks = response.chunks || Cuecard::SSE.split_chunks(response.content_text, count: chunk_count)
          chunks.map { |text| [{ "text" => text }] }
        end
      end

      def generate_content_payload(model, parts, finish_reason:, usage:, response_id:)
        candidate = {
          "content" => { "parts" => parts, "role" => "model" },
          "index" => 0
        }
        candidate["finishReason"] = finish_reason if finish_reason

        payload = {
          "candidates" => [candidate],
          "modelVersion" => model,
          "responseId" => response_id
        }
        payload["usageMetadata"] = usage if usage
        payload
      end

      def build_usage(usage)
        u = usage || {}
        input_tokens = (u[:input_tokens] || u["input_tokens"] || 12).to_i
        output_tokens = (u[:output_tokens] || u["output_tokens"] || 16).to_i
        {
          "promptTokenCount" => input_tokens,
          "candidatesTokenCount" => output_tokens,
          "totalTokenCount" => input_tokens + output_tokens
        }
      end

      def resolve_grpc_status(status, type)
        return type if type.is_a?(String) && type.match?(/\A[A-Z][A-Z_]+\z/)

        GRPC_STATUS_BY_HTTP.fetch(status.to_i, "INVALID_ARGUMENT")
      end

      def format_retry_delay(value)
        num = value.to_f
        num == num.to_i ? "#{num.to_i}s" : "#{num}s"
      end

      def normalize_tool_call(call)
        args = call[:arguments] || call["arguments"] || call[:input] || call["input"] || {}
        {
          id: call[:id] || call["id"] || generate_id("call_cuecard"),
          name: (call[:name] || call["name"]).to_s,
          arguments: stringify_keys(args)
        }
      end
    end
  end
end
