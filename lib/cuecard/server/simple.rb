# frozen_string_literal: true

require "json"
require "socket"
require "stringio"
require_relative "http_codec"

module Cuecard
  module Server
    class Simple
      NO_BODY_STATUSES = [204, 304].freeze
      READ_TIMEOUT = 10.0

      attr_reader :app, :host, :port

      def initialize(app, host: "127.0.0.1", port: 4700, errors: $stderr, read_timeout: READ_TIMEOUT)
        @app = app
        @host = host
        @port = port.to_i
        @errors = errors
        @read_timeout = read_timeout
        @server = nil
        @running = false
        @stopped = false
        @mutex = Mutex.new
        @threads = []
        @clients = []
      end

      def bind
        @mutex.synchronize do
          return @port if @stopped || @server

          @server = TCPServer.new(@host, @port)
          @port = @server.addr[1]
        end
      end

      def start
        return if @mutex.synchronize { @stopped }

        bind
        should_run = @mutex.synchronize do
          next false if @stopped

          @running = true
          true
        end
        accept_loop if should_run
      ensure
        stop
      end

      alias run start

      def stop
        server = clients = threads = nil
        @mutex.synchronize do
          @stopped = true
          @running = false
          server = @server
          @server = nil
          clients = @clients.dup
          threads = @threads.dup
        end

        close_quietly(server)
        clients.each { |socket| close_quietly(socket) }
        join_threads(threads)
      end

      def running?
        @mutex.synchronize { @running }
      end

      private

      def accept_loop
        loop do
          server = @mutex.synchronize { @server }
          break unless server && running?

          spawn_connection(server.accept)
        rescue IOError, Errno::EBADF, Errno::EINVAL, Errno::ECONNABORTED
          break unless running?
        end
      end

      def spawn_connection(client)
        @mutex.synchronize do
          if @stopped
            close_quietly(client)
            return
          end

          @clients << client
          thread = Thread.new(client) do |socket|
            handle_connection(socket)
          ensure
            close_quietly(socket)
            @mutex.synchronize do
              @clients.delete(socket)
              @threads.delete(Thread.current)
            end
          end
          @threads << thread
        end
      end

      def handle_connection(socket)
        state = { headers_sent: false }
        request_line = HttpCodec.read_line(socket, @read_timeout)
        return unless request_line

        method, target, protocol = request_line.chomp.split(" ", 3)
        return send_simple_error(socket, 400, "Malformed HTTP request line") unless method && target

        headers = HttpCodec.read_headers(socket, @read_timeout)
        send_continue_if_expected(socket, protocol, headers)
        body = HttpCodec.read_body(socket, headers, @read_timeout)
        env = build_env(method, target, protocol || "HTTP/1.1", headers, body)

        status, resp_headers, resp_body = @app.call(env)
        write_response(socket, status.to_i, resp_headers, resp_body,
                       head_only: method.upcase == "HEAD", http_version: protocol, state: state)
      rescue HttpCodec::RequestError => e
        send_simple_error(socket, e.status, e.message) unless state[:headers_sent]
      rescue IOError, Errno::EPIPE, Errno::ECONNRESET, Errno::ETIMEDOUT
        nil
      rescue StandardError => e
        if state[:headers_sent]
          @errors&.puts("[cuecard] mid-stream error: #{e.class}: #{e.message}")
        else
          send_simple_error(socket, 500, "Internal server error: #{e.message}")
        end
      end

      def send_continue_if_expected(socket, protocol, headers)
        return unless protocol == "HTTP/1.1" && headers["expect"].to_s.downcase == "100-continue"

        socket.write("HTTP/1.1 100 Continue\r\n\r\n")
        socket.flush
      end

      def build_env(method, target, protocol, headers, body)
        path, query = HttpCodec.split_target(target)
        server_name, server_port = HttpCodec.extract_host_port(headers["host"], @host, @port)
        env = {
          "REQUEST_METHOD" => method.upcase, "SCRIPT_NAME" => "",
          "PATH_INFO" => path, "QUERY_STRING" => query, "REQUEST_URI" => target,
          "SERVER_NAME" => server_name, "SERVER_PORT" => server_port, "SERVER_PROTOCOL" => protocol,
          "rack.version" => [1, 3], "rack.url_scheme" => "http", "rack.input" => StringIO.new(body),
          "rack.errors" => @errors, "rack.multithread" => true, "rack.multiprocess" => false, "rack.run_once" => false
        }
        assign_header_env(env, headers)
        env
      end

      def assign_header_env(env, headers)
        headers.each do |key, value|
          if key == "content-type"
            env["CONTENT_TYPE"] = value
          elsif key == "content-length"
            env["CONTENT_LENGTH"] = value
          else
            env["HTTP_#{key.upcase.tr("-", "_")}"] = value
          end
        end
      end

      def write_response(socket, status, raw_headers, body, head_only: false, http_version: "HTTP/1.1", state: nil)
        headers = (raw_headers || {}).transform_keys { |k| k.to_s.downcase }
        no_body = head_only || status < 200 || NO_BODY_STATUSES.include?(status)
        content_type = headers["content-type"].to_s.downcase
        http10 = http_version.to_s.upcase == "HTTP/1.0"
        stream = !no_body && !http10 && (content_type.start_with?("text/event-stream") || !body.is_a?(Array))

        if no_body
          write_head_only(socket, status, headers, state)
        elsif stream
          write_chunked_response(socket, status, headers, body, state)
        else
          write_buffered_response(socket, status, headers, body, state)
        end
      ensure
        body.close if body.respond_to?(:close)
      end

      def write_head_only(socket, status, headers, state = nil)
        headers["connection"] = "close"
        state[:headers_sent] = true if state
        socket.write(HttpCodec.format_head(status, headers))
        socket.flush
      end

      def write_buffered_response(socket, status, headers, body, state = nil)
        payload = String.new("", encoding: Encoding::BINARY)
        body.each { |chunk| payload << chunk.to_s.b }
        headers.delete("transfer-encoding")
        headers["content-length"] = payload.bytesize.to_s
        headers["connection"] = "close"
        state[:headers_sent] = true if state
        socket.write(HttpCodec.format_head(status, headers))
        socket.write(payload)
        socket.flush
      end

      def write_chunked_response(socket, status, headers, body, state = nil)
        headers.delete("content-length")
        headers["transfer-encoding"] = "chunked"
        headers["connection"] = "close"
        state[:headers_sent] = true if state
        socket.write(HttpCodec.format_head(status, headers))
        socket.flush

        body.each do |chunk|
          bytes = chunk.to_s.b
          next if bytes.empty?

          socket.write("#{bytes.bytesize.to_s(16)}\r\n#{bytes}\r\n")
          socket.flush
        end
        socket.write("0\r\n\r\n")
        socket.flush
      end

      def send_simple_error(socket, status, message)
        body = JSON.generate({ "error" => { "type" => "server_error", "message" => message } })
        write_buffered_response(socket, status, { "content-type" => "application/json" }, [body])
      rescue IOError, Errno::EPIPE, Errno::ECONNRESET
        nil
      end

      def close_quietly(io)
        io&.close
      rescue IOError, Errno::EBADF
        nil
      end

      def join_threads(threads)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2.0
        threads.each do |thread|
          next if thread == Thread.current

          remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
          break if remaining <= 0

          thread.join(remaining)
        end
      end
    end
  end
end
