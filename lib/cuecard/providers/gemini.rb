# frozen_string_literal: true

require "json"
require_relative "base"
require_relative "gemini_parser"

module Cuecard
  module Providers
    class Gemini < Base
      PATH_PATTERN = %r{
        \A(?:/v1beta|/v1)?/(?:models/(?:models/)?|tunedModels/)([^/:]+):
        (streamGenerateContent|generateContent|embedContent|batchEmbedContents|countTokens)\z
      }x
      MODELS_PATH_PATTERN = %r{\A(?:/v1beta|/v1)?/models\z}
      DEFAULT_MODELS = %w[gemini-3-flash-preview gemini-2.5-flash gemini-2.5-pro text-embedding-004].freeze

      GRPC_STATUS_BY_HTTP = {
        400 => "INVALID_ARGUMENT",
        401 => "UNAUTHENTICATED",
        403 => "PERMISSION_DENIED",
        404 => "NOT_FOUND",
        409 => "ABORTED",
        429 => "RESOURCE_EXHAUSTED",
        499 => "CANCELLED",
        500 => "INTERNAL",
        501 => "UNIMPLEMENTED",
        503 => "UNAVAILABLE",
        504 => "DEADLINE_EXCEEDED",
        529 => "UNAVAILABLE"
      }.freeze

      ENDPOINT_MAP = {
        "generateContent" => :generate_content,
        "streamGenerateContent" => :stream_generate_content,
        "embedContent" => :embed_content,
        "batchEmbedContents" => :batch_embed_contents,
        "countTokens" => :count_tokens
      }.freeze

      def name
        :gemini
      end

      def base_urls
        ["https://generativelanguage.googleapis.com/v1beta"]
      end

      def match?(method, path)
        target = path.to_s
        return true if method == "POST" && PATH_PATTERN.match?(target)

        method == "GET" && MODELS_PATH_PATTERN.match?(target)
      end

      def parse_request(env, body)
        path = env["PATH_INFO"].to_s
        match = PATH_PATTERN.match(path)
        model = match ? match[1] : ""
        action = match ? match[2] : nil
        endpoint = action ? ENDPOINT_MAP.fetch(action) : :models
        contents = Array(body["contents"])
        schema, json_mode = RequestParser.extract_schema_config(body)

        Cuecard::Request.new(
          provider: name,
          endpoint: endpoint,
          model: model,
          system: RequestParser.extract_system(body),
          messages: contents,
          prompt_text: RequestParser.extract_prompt_for(endpoint, body, contents),
          schema: schema,
          json_mode: json_mode,
          tools: RequestParser.extract_tools(body["tools"]),
          tool_choice: RequestParser.extract_tool_choice(body),
          stream: endpoint == :stream_generate_content,
          images_count: RequestParser.count_media_parts(contents, kind: :image),
          documents_count: RequestParser.count_media_parts(contents, kind: :document),
          has_tool_results: RequestParser.has_tool_results?(contents),
          raw_body: body,
          headers: extract_headers(env),
          path: path,
          query: parse_query(env["QUERY_STRING"])
        )
      end

      def format_response(request, response)
        headers = response.headers.transform_keys { |k| k.to_s.downcase }
        return format_embed_content(request, headers) if request.endpoint == :embed_content
        return format_batch_embed(request, headers) if request.endpoint == :batch_embed_contents
        return format_count_tokens(request, headers) if request.endpoint == :count_tokens
        return format_models(headers) if request.endpoint == :models

        payload = generate_content_payload(
          request.model,
          build_parts(response),
          finish_reason: resolve_finish_reason(response),
          usage: build_usage(response.usage),
          response_id: generate_id("resp_cuecard")
        )
        json_response(response.status, payload, headers)
      end

      def format_stream(request, response, delay: 0.0, chunk_count: 3)
        chunks = build_stream_chunks(request.model, response, chunk_count)
        extra_headers = response.headers.transform_keys { |k| k.to_s.downcase }

        if request.query["alt"] == "sse"
          frames = chunks.map { |chunk| Cuecard::SSE.frame(chunk) }
          sse_response(frames, delay: delay, headers: extra_headers)
        else
          sleep(delay) if delay.to_f.positive?
          headers = { "content-type" => "application/json; charset=UTF-8" }.merge(extra_headers)
          [200, headers, [JSON.generate(chunks)]]
        end
      end

      def format_error(status:, type:, message:, code: nil, retry_after: nil, request_id: nil)
        _ = code
        http_status = status.to_i
        grpc_status = resolve_grpc_status(http_status, type)
        error_body = { "code" => http_status, "message" => message.to_s, "status" => grpc_status }
        if retry_after
          error_body["details"] = [
            { "@type" => "type.googleapis.com/google.rpc.RetryInfo", "retryDelay" => format_retry_delay(retry_after) }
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
          "POST /v1beta/models/:model:streamGenerateContent",
          "POST /v1beta/models/:model:embedContent",
          "POST /v1beta/models/:model:batchEmbedContents",
          "POST /v1beta/models/:model:countTokens",
          "GET /v1beta/models"
        ]
      end

      private

      def format_embed_content(request, headers)
        dims = (request.raw_body["outputDimensionality"] || request.raw_body["output_dimensionality"] || 8).to_i
        vector = deterministic_vector(request.prompt_text, dimensions: dims)
        json_response(200, { "embedding" => { "values" => vector } }, headers)
      end

      def format_batch_embed(request, headers)
        reqs = Array(request.raw_body["requests"])
        embeddings = reqs.map do |entry|
          item = entry.is_a?(Hash) ? entry : {}
          content = item["content"].is_a?(Hash) ? item["content"] : {}
          text = RequestParser.extract_text_from_parts(content["parts"]).to_s
          dims = (item["outputDimensionality"] || item["output_dimensionality"] || 8).to_i
          { "values" => deterministic_vector(text, dimensions: dims) }
        end
        json_response(200, { "embeddings" => embeddings }, headers)
      end

      def format_count_tokens(request, headers)
        json_response(200, { "totalTokens" => estimate_tokens(request.raw_body) }, headers)
      end

      def format_models(headers)
        models = DEFAULT_MODELS.map do |id|
          { "name" => "models/#{id}", "displayName" => id,
            "supportedGenerationMethods" => %w[generateContent countTokens] }
        end
        json_response(200, { "models" => models }, headers)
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
        finish = resolve_finish_reason(response)

        part_groups.each_with_index.map do |parts, idx|
          last = idx == part_groups.size - 1
          generate_content_payload(model, parts, finish_reason: last ? finish : nil,
                                                 usage: last ? usage : nil, response_id: resp_id)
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

      def resolve_finish_reason(response)
        raw = response.stop_reason&.to_s
        case raw
        when nil, "", "end_turn", "stop", "tool_use" then "STOP"
        when "length", "max_tokens", "max_output_tokens" then "MAX_TOKENS"
        when "content_filter" then "SAFETY"
        else raw.upcase
        end
      end

      def generate_content_payload(model, parts, finish_reason:, usage:, response_id:)
        candidate = { "content" => { "parts" => parts, "role" => "model" }, "index" => 0 }
        candidate["finishReason"] = finish_reason if finish_reason

        payload = { "candidates" => [candidate], "modelVersion" => model, "responseId" => response_id }
        payload["usageMetadata"] = usage if usage
        payload
      end

      def build_usage(usage)
        u = usage || {}
        input_tokens = (u[:input_tokens] || u["input_tokens"] ||
                        u[:promptTokenCount] || u["promptTokenCount"] || 12).to_i
        output_tokens = (u[:output_tokens] || u["output_tokens"] ||
                         u[:candidatesTokenCount] || u["candidatesTokenCount"] || 16).to_i
        meta = {
          "promptTokenCount" => input_tokens,
          "candidatesTokenCount" => output_tokens,
          "totalTokenCount" => input_tokens + output_tokens
        }
        cached = u[:cachedContentTokenCount] || u["cachedContentTokenCount"]
        thoughts = u[:thoughtsTokenCount] || u["thoughtsTokenCount"]
        meta["cachedContentTokenCount"] = cached.to_i unless cached.nil?
        meta["thoughtsTokenCount"] = thoughts.to_i unless thoughts.nil?
        meta
      end

      def resolve_grpc_status(status, type)
        return type if type.is_a?(String) && type.match?(/\A[A-Z][A-Z_]+\z/)

        GRPC_STATUS_BY_HTTP.fetch(status.to_i, "INVALID_ARGUMENT")
      end

      def format_retry_delay(value)
        num = value.to_f
        num = 0.0 if !num.finite? || num.negative?
        return "#{num.to_i}s" if num == num.to_i

        formatted = format("%.9f", num).sub(/0+\z/, "").delete_suffix(".")
        "#{formatted}s"
      end

      def normalize_tool_call(call)
        args = call[:arguments] || call["arguments"] || call[:input] || call["input"] || {}
        { id: call[:id] || call["id"] || generate_id("call_cuecard"),
          name: (call[:name] || call["name"]).to_s,
          arguments: stringify_keys(args) }
      end
    end
  end
end
