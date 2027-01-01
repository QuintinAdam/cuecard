# frozen_string_literal: true

require "fileutils"
require "monitor"
require "stringio"
require "timeout"
require_relative "../../cuecard"
require_relative "../server/simple"

module Cuecard
  module Server
    module WEBrickAdapter
      NO_BODY_STATUSES = [204, 304].freeze

      module ServletMethods
        def dispatch_rack(req, res, head_only:)
          status, headers, body = @app.call(build_rack_env(req))
          apply_response(res, status.to_i, headers, body, head_only: head_only)
        end

        def build_rack_env(req)
          env = {
            "REQUEST_METHOD" => req.request_method,
            "SCRIPT_NAME" => "",
            "PATH_INFO" => req.path.to_s,
            "QUERY_STRING" => req.query_string.to_s,
            "REQUEST_URI" => req.unparsed_uri.to_s,
            "SERVER_NAME" => req.host.to_s,
            "SERVER_PORT" => req.port.to_s,
            "SERVER_PROTOCOL" => "HTTP/#{req.http_version}",
            "rack.version" => [1, 3],
            "rack.url_scheme" => "http",
            "rack.input" => StringIO.new(req.body.to_s.b),
            "rack.errors" => $stderr,
            "rack.multithread" => true,
            "rack.multiprocess" => false,
            "rack.run_once" => false
          }
          assign_headers(env, req)
          env
        end

        def assign_headers(env, req)
          req.each do |key, value|
            lower = key.downcase
            if lower == "content-type"
              env["CONTENT_TYPE"] = value
            elsif lower == "content-length"
              env["CONTENT_LENGTH"] = value
            else
              env["HTTP_#{lower.upcase.tr("-", "_")}"] = value
            end
          end
        end

        def apply_response(res, status, raw_headers, body, head_only:)
          res.status = status
          headers = (raw_headers || {}).transform_keys { |k| k.to_s.downcase }
          headers.each { |key, value| res[key] = value.is_a?(Array) ? value.join(", ") : value.to_s }

          if head_only || status < 200 || NO_BODY_STATUSES.include?(status)
            body.close if body.respond_to?(:close)
            return
          end

          content_type = headers["content-type"].to_s.downcase
          if content_type.start_with?("text/event-stream") || !body.is_a?(Array)
            stream_body(res, body)
          else
            buffer_body(res, body)
          end
        end

        def stream_body(res, body)
          res.header.delete("content-length")
          res.chunked = true
          reader, writer = IO.pipe
          res.body = reader
          Thread.new { pump_stream(body, writer) }
        rescue StandardError
          reader&.close unless reader&.closed?
          writer&.close unless writer&.closed?
          raise
        end

        def pump_stream(body, writer)
          body.each do |chunk|
            bytes = chunk.to_s.b
            next if bytes.empty?

            writer.write(bytes)
            writer.flush
          end
        rescue IOError, Errno::EPIPE, Errno::ECONNRESET
          nil
        rescue StandardError => e
          warn "[cuecard] stream error: #{e.class}: #{e.message}"
        ensure
          body.close if body.respond_to?(:close)
          writer.close unless writer.closed?
        end

        def buffer_body(res, body)
          payload = String.new("", encoding: Encoding::BINARY)
          body.each { |chunk| payload << chunk.to_s.b }
          res.body = payload
        ensure
          body.close if body.respond_to?(:close)
        end
      end

      def self.servlet_class
        @servlet_class ||= Class.new(WEBrick::HTTPServlet::AbstractServlet) do
          include ServletMethods

          def initialize(server, app)
            super(server)
            @app = app
          end

          %w[GET POST PUT DELETE OPTIONS HEAD PATCH].each do |verb|
            define_method(:"do_#{verb}") do |req, res|
              dispatch_rack(req, res, head_only: verb == "HEAD")
            end
          end
        end
      end
    end

    class Runner
      DEFAULT_CONFIG_PATH = "config/cuecard.rb"
      ALLOWED_SERVERS = %w[auto puma webrick simple].freeze
      LOOPBACK_HOSTS = %w[127.0.0.1 localhost ::1 [::1]].freeze

      attr_reader :app, :host, :port, :delay, :state_dir, :config_path,
                  :seed, :chosen_server, :quiet, :log, :auto_call_tools,
                  :max_recorded_requests

      def initialize(
        host: "127.0.0.1",
        port: 4700,
        delay: 0.0,
        state_dir: nil,
        config_path: nil,
        seed: nil,
        server: "auto",
        quiet: false,
        log: $stdout,
        auto_call_tools: false,
        max_recorded_requests: 500
      )
        @host = host.to_s
        @port = port.to_i
        @delay = delay.to_f
        @state_dir = state_dir
        @config_path = config_path
        @seed = seed
        @server_preference = server.to_s.downcase
        @quiet = quiet ? true : false
        @log = log
        @auto_call_tools = auto_call_tools ? true : false
        @max_recorded_requests = max_recorded_requests

        @chosen_server = nil
        @server_instance = nil
        @ready = false
        @stopping = false
        @running = false
        @mutex = Monitor.new
        @cond = @mutex.new_cond

        validate_server_preference!
        @app = build_app
        load_config_file!
      end

      def run(trap_signals: true)
        prepare_state_dir!
        warn_non_loopback!
        @chosen_server, adapter = resolve_server
        already_stopping = @mutex.synchronize do
          @server_instance = adapter
          @running = !@stopping
          @stopping
        end
        return shutdown_adapter(@chosen_server, adapter) if already_stopping

        previous_handlers = trap_signals ? install_signal_handlers : {}
        start_adapter(adapter)
      ensure
        restore_signal_handlers(previous_handlers) if previous_handlers
        cleanup_after_run(adapter)
      end

      alias start run

      def stop
        adapter = nil
        chosen = nil
        @mutex.synchronize do
          return if @stopping

          @stopping = true
          adapter = @server_instance
          chosen = @chosen_server
        end

        shutdown_adapter(chosen, adapter) if adapter
      end

      def running?
        @mutex.synchronize { @running }
      end

      def ready?
        @mutex.synchronize { @ready }
      end

      def wait_until_ready(timeout: 5.0)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
        @mutex.synchronize do
          until @ready
            remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
            raise Timeout::Error, "Cuecard server did not become ready within #{timeout}s" if remaining <= 0

            @cond.wait(remaining)
          end
        end
        @port
      end

      private

      def validate_server_preference!
        return if ALLOWED_SERVERS.include?(@server_preference)

        raise ConfigurationError,
              "Unknown server '#{@server_preference}'. Expected one of: #{ALLOWED_SERVERS.join(", ")}"
      end

      def warn_non_loopback!
        return if LOOPBACK_HOSTS.include?(@host.downcase)

        warn "[cuecard] WARNING: binding to non-loopback host '#{@host}'; " \
             "/_cuecard/requests exposes recorded prompts without authentication."
      end

      def prepare_state_dir!
        return if @state_dir.nil? || @state_dir.to_s.empty?

        FileUtils.mkdir_p(@state_dir)
      end

      def build_app
        effective_seed = @seed.nil? ? Cuecard.config.seed : @seed
        Cuecard::App.new(
          state_dir: @state_dir,
          delay: @delay,
          seed: effective_seed,
          log: @quiet ? nil : @log,
          auto_call_tools: @auto_call_tools,
          max_recorded_requests: @max_recorded_requests
        )
      end

      def load_config_file!
        if @config_path
          Cuecard.load_config(@config_path, app: @app)
        elsif File.file?(DEFAULT_CONFIG_PATH)
          Cuecard.load_config(DEFAULT_CONFIG_PATH, app: @app)
        end
      end

      def resolve_server
        case @server_preference
        when "auto" then try_puma || try_webrick || build_simple
        when "puma"
          try_puma || raise(ConfigurationError, "Puma is not available. Install the 'puma' gem or use --server simple.")
        when "webrick"
          try_webrick || raise(ConfigurationError,
                               "WEBrick is not available. Install the 'webrick' gem or use --server simple.")
        when "simple" then build_simple
        end
      end

      def try_puma
        require "puma"
        options = { min_threads: 1, max_threads: 16, silent: true }
        options[:log_writer] = Puma::LogWriter.null if defined?(Puma::LogWriter) && Puma::LogWriter.respond_to?(:null)
        events = defined?(Puma::Events) ? Puma::Events.new : nil
        server = Puma::Server.new(@app, events, options)
        server.add_tcp_listener(@host, @port)
        ["puma", server]
      rescue LoadError
        nil
      end

      def try_webrick
        require "webrick"
        server = WEBrick::HTTPServer.new(
          BindAddress: @host,
          Port: @port,
          Logger: WEBrick::Log.new(File::NULL),
          AccessLog: [],
          DoNotReverseLookup: true
        )
        server.mount("/", WEBrickAdapter.servlet_class, @app)
        ["webrick", server]
      rescue LoadError
        nil
      end

      def build_simple
        server = Cuecard::Server::Simple.new(@app, host: @host, port: @port)
        server.bind
        ["simple", server]
      end

      def start_adapter(adapter)
        case @chosen_server
        when "puma"
          mark_ready(adapter.connected_ports.first)
          adapter.run(true).join
        when "webrick"
          mark_ready(adapter.listeners.first.addr[1])
          adapter.start
        when "simple"
          mark_ready(adapter.port)
          adapter.start
        end
      end

      def shutdown_adapter(chosen, adapter)
        case chosen
        when "puma" then adapter.stop(true)
        when "webrick" then adapter.shutdown
        when "simple" then adapter.stop
        end
      rescue StandardError
        nil
      end

      def cleanup_after_run(adapter)
        chosen = @mutex.synchronize do
          @running = false
          @ready = false
          @chosen_server
        end
        shutdown_adapter(chosen, adapter) if adapter
        stop_signal_watcher
      end

      def mark_ready(bound_port)
        @mutex.synchronize do
          @port = bound_port.to_i if bound_port
          @ready = true
          @cond.broadcast
        end
        print_banner
      end

      def print_banner
        return if @quiet || !@log

        state_label = @app.config.state_dir || "none"
        @log.puts(
          "[cuecard] http://#{@host}:#{@port}  delay=#{@app.config.delay}s  " \
          "state_dir=#{state_label}  server=#{@chosen_server}"
        )
        @log.flush if @log.respond_to?(:flush)
      end

      def install_signal_handlers
        @sig_read, @sig_write = IO.pipe
        @sig_thread = Thread.new do
          stop if @sig_read.read(1)
        rescue IOError
          nil
        end
        writer = @sig_write
        %w[INT TERM].to_h do |sig|
          [sig, Signal.trap(sig) { writer.write_nonblock("s", exception: false) }]
        end
      end

      def stop_signal_watcher
        return unless @sig_read

        @sig_write.close unless @sig_write.closed?
        @sig_read.close unless @sig_read.closed?
        @sig_thread&.join(1.0)
        @sig_read = @sig_write = @sig_thread = nil
      rescue IOError
        nil
      end

      def restore_signal_handlers(previous_handlers)
        previous_handlers.each do |sig, handler|
          Signal.trap(sig, handler)
        rescue ArgumentError
          nil
        end
      end
    end
  end
end
