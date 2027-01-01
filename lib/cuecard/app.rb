# frozen_string_literal: true

require "json"
require "monitor"
require "securerandom"

module Cuecard
  class App
    MAX_BODY_BYTES = 16 * 1024 * 1024
    CORS_HEADERS = {
      "access-control-allow-origin" => "*",
      "access-control-allow-methods" => "GET, POST, PUT, PATCH, DELETE, OPTIONS, HEAD",
      "access-control-allow-headers" => "content-type, authorization, x-api-key, anthropic-version, x-goog-api-key"
    }.freeze
    GEMINI_PATH_HINT = %r{
      \A(?:/v1beta/|/v1/models/)|
      :(?:generateContent|streamGenerateContent|embedContent|batchEmbedContents|countTokens)\z
    }x

    attr_reader :recorder, :responders, :faults, :synthesizer, :config

    def initialize(
      providers: nil,
      state_dir: Cuecard.config.state_dir,
      delay: Cuecard.config.delay,
      seed: Cuecard.config.seed,
      log: Cuecard.config.log,
      auto_call_tools: Cuecard.config.auto_call_tools,
      max_recorded_requests: Cuecard.config.max_recorded_requests,
      stream_chunks: Cuecard.config.stream_chunks,
      prefer_examples: Cuecard.config.prefer_examples,
      responders: nil,
      recorder: nil,
      faults: nil
    )
      @monitor = Monitor.new
      @log_monitor = Monitor.new
      @config = Cuecard.config.dup_for_app
      @config.state_dir = state_dir
      @config.delay = validate_delay(delay)
      @config.seed = seed
      @config.log = log
      @config.auto_call_tools = auto_call_tools
      @config.max_recorded_requests = max_recorded_requests
      @config.stream_chunks = validate_stream_chunks(stream_chunks)
      @config.prefer_examples = prefer_examples ? true : false

      @providers = providers ? Array(providers) : Cuecard.providers.dup
      @recorder = recorder || Recorder.new(max_requests: max_recorded_requests)
      @responders = responders || ResponderRegistry.new
      @faults = faults || FaultInjector.new(state_dir: state_dir)
      @synthesizer = SchemaSynthesizer.new(seed: seed, prefer_examples: @config.prefer_examples)
    end

    def call(env)
      method = env["REQUEST_METHOD"].to_s.upcase
      path = env["PATH_INFO"].to_s

      return [204, CORS_HEADERS.dup, []] if method == "OPTIONS"
      return handle_health(head_only: method == "HEAD") if %w[GET HEAD].include?(method) &&
                                                           %w[/health /_cuecard/health].include?(path)
      return handle_get_requests if method == "GET" && path == "/_cuecard/requests"
      return handle_delete_requests if method == "DELETE" && path == "/_cuecard/requests"

      provider = find_provider(method, path)
      return handle_not_found(method, path) unless provider

      dispatch_provider(provider, env)
    end

    def register_provider(provider)
      @monitor.synchronize do
        @providers.reject! { |existing| existing.name == provider.name }
        @providers << provider
      end
      provider
    end

    def providers
      @monitor.synchronize { @providers.dup }
    end

    def reset!(clear_global_responders: false)
      @recorder.clear!
      @faults.clear!
      clear_global_responders ? @responders.clear! : @responders.reset_scoped!
    end

    private

    def dispatch_provider(provider, env)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      body_hash = parse_json_body(env)
      request = provider.parse_request(env, body_hash)

      if (fault = @faults.next_fault)
        @recorder.record(request)
        result = render_fault(provider, fault)
        log_request(request, result[0], started, fault: fault[:kind])
        return result
      end

      delay = @faults.current_delay(@config.delay)
      response = resolve_response(request)
      @recorder.record(request, response: response)
      result = render_response(provider, request, response, delay)
      log_request(request, result[0], started)
      result
    rescue JSON::ParserError, InvalidRequestBodyError => e
      status = e.is_a?(InvalidRequestBodyError) ? e.status : 400
      result = provider.format_error(
        status: status,
        type: status == 400 ? "invalid_request_error" : nil,
        message: "Invalid JSON request body: #{e.message}",
        request_id: "req_cuecard_#{SecureRandom.hex(6)}"
      )
      log_line("[cuecard] #{provider.name} invalid_json #{result[0]}")
      result
    end

    def resolve_response(request)
      entry = @responders.match(request)
      if entry
        coerced = Cuecard::Response.coerce(entry.handler.call(request))
        return coerced if coerced
      end

      synthesize_default(request)
    end

    def synthesize_default(request)
      if should_auto_call_tool?(request)
        tool = pick_target_tool(request)
        if tool
          args = tool[:input_schema] ? @synthesizer.synthesize(tool[:input_schema], seed: @config.seed) : {}
          args = {} unless args.is_a?(Hash)
          return Cuecard::Response.tool_call(tool[:name], args)
        end
      end

      if request.schema
        data = @synthesizer.synthesize(request.schema, seed: @config.seed)
        return Cuecard::Response.json(data)
      end

      if request.json_mode?
        return Cuecard::Response.json({ "status" => "ok",
                                        "message" => "Cuecard sample JSON reply" })
      end

      Cuecard::Response.text("Cuecard sample reply for #{request.model.empty? ? request.provider : request.model}.")
    end

    def callable_tools(request)
      request.tools.reject { |t| t[:input_schema].nil? && t[:server_tool] }
    end

    def should_auto_call_tool?(request)
      return false if request.tools.empty? || request.tool_choice[:mode] == :none ||
                      request.has_tool_results? || callable_tools(request).empty?

      request.forced_tool? || @config.auto_call_tools
    end

    def pick_target_tool(request)
      target_name = request.tool_choice[:name]
      return request.tools.find { |t| t[:name].to_s == target_name.to_s } if target_name

      callable_tools(request).first
    end

    def render_fault(provider, fault)
      spec = provider.fault_spec(fault)
      provider.format_error(
        status: spec[:status],
        type: spec[:type],
        code: spec[:code],
        message: spec[:message],
        retry_after: spec[:retry_after],
        request_id: "req_cuecard_#{SecureRandom.hex(6)}"
      )
    end

    def render_response(provider, request, response, delay)
      effective_delay = safe_response_delay(response.delay, delay)
      if response.error?
        sleep(effective_delay) if effective_delay.positive?
        return render_response_error(provider, response)
      end

      if request.stream?
        provider.format_stream(
          request,
          response,
          delay: effective_delay,
          chunk_count: @config.stream_chunks
        )
      else
        sleep(effective_delay) if effective_delay.positive?
        provider.format_response(request, response)
      end
    end

    def render_response_error(provider, response)
      err = response.error
      status, headers, body = provider.format_error(
        status: err[:status],
        type: err[:type],
        code: err[:code],
        message: err[:message],
        retry_after: err[:retry_after],
        request_id: "req_cuecard_#{SecureRandom.hex(6)}"
      )
      extra = response.headers.transform_keys { |k| k.to_s.downcase }
      [status, headers.merge(extra), body]
    end

    def find_provider(method, path)
      providers.find { |provider| provider.match?(method, path) }
    end

    def parse_json_body(env)
      input = env["rack.input"]
      return {} unless input

      raw = read_limited_input(input)
      return {} if raw.bytesize.zero?

      utf8 = raw.force_encoding(Encoding::UTF_8)
      raise InvalidRequestBodyError.new("Body must be valid UTF-8", status: 400) unless utf8.valid_encoding?
      return {} if utf8.strip.empty?

      parsed = JSON.parse(utf8)
      raise InvalidRequestBodyError.new("Expected a JSON object", status: 400) unless parsed.is_a?(Hash)

      parsed
    end

    def read_limited_input(input)
      chunk = input.read(MAX_BODY_BYTES + 1).to_s
      input.rewind if input.respond_to?(:rewind)
      raise InvalidRequestBodyError.new("Request body exceeds #{MAX_BODY_BYTES} bytes", status: 413) if
        chunk.bytesize > MAX_BODY_BYTES

      chunk
    end

    def handle_health(head_only: false)
      body = JSON.generate(
        "status" => "ok",
        "version" => Cuecard::VERSION,
        "providers" => providers.map { |p| p.name.to_s },
        "requests_recorded" => @recorder.size
      )
      headers = { "content-type" => "application/json", "content-length" => body.bytesize.to_s }
      [200, headers, head_only ? [] : [body]]
    end

    def handle_get_requests
      body = { "requests" => @recorder.requests.map(&:to_h) }
      [200, { "content-type" => "application/json" }, [JSON.generate(body)]]
    end

    def handle_delete_requests
      @recorder.clear!
      [204, {}, []]
    end

    def handle_not_found(method, path)
      list = providers
      endpoints = list.flat_map(&:endpoint_descriptions)
      message = "Cuecard does not handle #{method} #{path}."
      message += " Supported endpoints: #{endpoints.join(", ")}." unless endpoints.empty?

      provider = provider_for_path(list, path)
      if provider
        return provider.format_error(
          status: 404,
          type: nil,
          code: "not_found",
          message: message,
          request_id: "req_cuecard_#{SecureRandom.hex(6)}"
        )
      end

      body = { "type" => "error", "error" => { "type" => "not_found_error", "message" => message } }
      [404, { "content-type" => "application/json" }, [JSON.generate(body)]]
    end

    def provider_for_path(list, path)
      return list.find { |p| p.name == :gemini } if GEMINI_PATH_HINT.match?(path)
      return list.find { |p| p.name == :anthropic } if path.start_with?("/v1/messages")
      return list.find { |p| p.name == :openai } if path.start_with?("/v1/chat/", "/v1/responses", "/v1/embeddings",
                                                                     "/v1/models")

      nil
    end

    def validate_delay(value)
      num = Float(value)
      num.finite? && num >= 0 ? num : 0.0
    rescue ArgumentError, TypeError
      0.0
    end

    def validate_stream_chunks(value)
      count = value.to_i
      count.positive? ? count : 1
    end

    def safe_response_delay(response_delay, default_delay)
      return default_delay if response_delay.nil?

      num = Float(response_delay)
      num.finite? && num.positive? ? num : 0.0
    rescue ArgumentError, TypeError
      0.0
    end

    def log_request(request, status, started, fault: nil)
      return unless @config.log

      elapsed_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round
      parts = ["[cuecard] #{request.provider}/#{request.model}"]
      parts << "keys=#{request.schema_properties.sort.join(",")}" unless request.schema_properties.empty?
      parts << "tools=#{request.tool_names.join(",")}" unless request.tool_names.empty?
      parts << "images=#{request.images_count}" if request.images_count.positive?
      parts << "docs=#{request.documents_count}" if request.documents_count.positive?
      parts << "stream=true" if request.stream?
      parts << "fault=#{fault}" if fault
      parts << "#{status} #{elapsed_ms}ms"
      log_line(parts.join(" "))
    end

    def log_line(text)
      logger = @config.log
      return unless logger

      @log_monitor.synchronize { logger.puts(text) }
    end

    class InvalidRequestBodyError < StandardError
      attr_reader :status

      def initialize(message, status: 400)
        super(message)
        @status = status
      end
    end
  end
end
