# frozen_string_literal: true

require "json"
require "securerandom"

module Cuecard
  class App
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
      responders: nil,
      recorder: nil,
      faults: nil
    )
      @config = Cuecard.config.dup_for_app
      @config.state_dir = state_dir
      @config.delay = delay.to_f
      @config.seed = seed
      @config.log = log
      @config.auto_call_tools = auto_call_tools
      @config.max_recorded_requests = max_recorded_requests
      @config.stream_chunks = stream_chunks

      @providers = providers ? Array(providers) : Cuecard.providers.dup
      @recorder = recorder || Recorder.new(max_requests: max_recorded_requests)
      @responders = responders || ResponderRegistry.new
      @faults = faults || FaultInjector.new(state_dir: state_dir)
      @synthesizer = SchemaSynthesizer.new(seed: seed)
    end

    def call(env)
      method = env["REQUEST_METHOD"].to_s.upcase
      path = env["PATH_INFO"].to_s

      return handle_health if method == "GET" && %w[/health /_cuecard/health].include?(path)
      return handle_get_requests if method == "GET" && path == "/_cuecard/requests"
      return handle_delete_requests if method == "DELETE" && path == "/_cuecard/requests"

      provider = find_provider(method, path)
      return handle_not_found(method, path) unless provider

      dispatch_provider(provider, env)
    end

    def register_provider(provider)
      @providers << provider
      provider
    end

    def providers
      @providers.dup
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
      @recorder.record(request)

      if (fault = @faults.next_fault)
        result = render_fault(provider, fault)
        log_request(request, result[0], started, fault: fault[:kind])
        return result
      end

      delay = @faults.current_delay(@config.delay)
      response = resolve_response(request)
      result = render_response(provider, request, response, delay)
      log_request(request, result[0], started)
      result
    rescue JSON::ParserError => e
      result = provider.format_error(
        status: 400,
        type: "invalid_request_error",
        message: "Invalid JSON request body: #{e.message}",
        request_id: "req_cuecard_#{SecureRandom.hex(6)}"
      )
      log_line("[cuecard] #{provider.name} invalid_json 400")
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
        args = tool[:input_schema] ? @synthesizer.synthesize(tool[:input_schema], seed: @config.seed) : {}
        args = {} unless args.is_a?(Hash)
        return Cuecard::Response.tool_call(tool[:name], args)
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

    def should_auto_call_tool?(request)
      return false if request.tools.empty?
      return false if request.tool_choice[:mode] == :none
      return false if request.has_tool_results?

      request.forced_tool? || @config.auto_call_tools
    end

    def pick_target_tool(request)
      target_name = request.tool_choice[:name]
      if target_name
        found = request.tools.find { |t| t[:name].to_s == target_name.to_s }
        return found if found
      end
      request.tools.first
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
      if response.error?
        err = response.error
        return provider.format_error(
          status: err[:status],
          type: err[:type] || "invalid_request_error",
          code: err[:code],
          message: err[:message],
          retry_after: err[:retry_after],
          request_id: "req_cuecard_#{SecureRandom.hex(6)}"
        )
      end

      effective_delay = response.delay.nil? ? delay : response.delay.to_f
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

    def find_provider(method, path)
      @providers.find { |provider| provider.match?(method, path) }
    end

    def parse_json_body(env)
      input = env["rack.input"]
      return {} unless input

      raw = input.read.to_s
      input.rewind if input.respond_to?(:rewind)
      return {} if raw.strip.empty?

      parsed = JSON.parse(raw)
      parsed.is_a?(Hash) ? parsed : {}
    end

    def handle_health
      body = {
        "status" => "ok",
        "version" => Cuecard::VERSION,
        "providers" => @providers.map { |p| p.name.to_s },
        "requests_recorded" => @recorder.size
      }
      [200, { "content-type" => "application/json" }, [JSON.generate(body)]]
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
      endpoints = @providers.flat_map(&:endpoint_descriptions)
      message = "Cuecard does not handle #{method} #{path}."
      message += " Supported endpoints: #{endpoints.join(", ")}." unless endpoints.empty?
      body = { "type" => "error", "error" => { "type" => "not_found_error", "message" => message } }
      [404, { "content-type" => "application/json" }, [JSON.generate(body)]]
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
      @config.log&.puts(text)
    end
  end
end
