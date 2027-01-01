# frozen_string_literal: true

require "json"
require "socket"
require "stringio"
require "uri"

module Cuecard
  module Server
    class Simple
      STATUS_TEXT = {
        100 => "Continue", 200 => "OK", 201 => "Created", 202 => "Accepted",
        204 => "No Content", 301 => "Moved Permanently", 302 => "Found",
        304 => "Not Modified", 400 => "Bad Request", 401 => "Unauthorized",
        403 => "Forbidden", 404 => "Not Found", 405 => "Method Not Allowed",
        408 => "Request Timeout", 409 => "Conflict", 422 => "Unprocessable Entity",
        429 => "Too Many Requests", 500 => "Internal Server Error",
        502 => "Bad Gateway", 503 => "Service Unavailable",
        504 => "Gateway Timeout", 529 => "Overloaded"
      }.freeze

      NO_BODY_STATUSES = [204, 304].freeze

      attr_reader :app, :host, :port

      def initialize(app, host: "127.0.0.1", port: 4700, errors: $stderr)
        @app = app
        @host = host
        @port = port.to_i
        @errors = errors
        @server = nil
        @running = false
        @mutex = Mutex.new
        @threads = []
      end

      def bind
        @mutex.synchronize do
          return @port if @server

          @server = TCPServer.new(@host, @port)
          @server.setsockopt(Socket::SOL_SOCKET, Socket::SO_REUSEADDR, true)
          @port = @server.addr[1]
        end
      end

      def start
        bind
        @mutex.synchronize { @running = true }
        accept_loop
      ensure
        stop
      end

      alias run start

      def stop
        server = nil
        threads = nil
        @mutex.synchronize do
          @running = false
          server = @server
          @server = nil
          threads = @threads.dup
        end

        close_quietly(server)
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

          client = server.accept
          spawn_connection(client)
        rescue IOError, Errno::EBADF, Errno::EINVAL, Errno::ECONNABORTED
          break unless running?
        end
      end

      def spawn_connection(client)
        thread = Thread.new(client) do |socket|
          handle_connection(socket)
        ensure
          close_quietly(socket)
          @mutex.synchronize { @threads.delete(Thread.current) }
        end
        @mutex.synchronize { @threads << thread }
      end

      def handle_connection(socket)
        request_line = socket.gets("\r\n")
        return unless request_line

        method, target, protocol = request_line.chomp("\r\n").split(" ", 3)
        return send_simple_error(socket, 400, "Malformed HTTP request line") unless method && target

        headers = read_headers(socket)
        body = read_body(socket, headers)
        env = build_env(method, target, protocol || "HTTP/1.1", headers, body)

        status, resp_headers, resp_body = @app.call(env)
        write_response(socket, status.to_i, resp_headers, resp_body, head_only: method == "HEAD")
      rescue IOError, Errno::EPIPE, Errno::ECONNRESET, Errno::ETIMEDOUT
        nil
      rescue StandardError => e
        send_simple_error(socket, 500, "Internal server error: #{e.message}")
      end

      def read_headers(socket)
        headers = {}
        while (line = socket.gets("\r\n"))
          stripped = line.chomp("\r\n")
          break if stripped.empty?

          name, value = stripped.split(":", 2)
          next unless name && value

          key = name.strip.downcase
          cleaned = value.strip
          headers[key] = headers.key?(key) ? "#{headers[key]}, #{cleaned}" : cleaned
        end
        headers
      end

      def read_body(socket, headers)
        transfer_encoding = headers["transfer-encoding"].to_s.downcase
        return read_chunked_body(socket) if transfer_encoding.include?("chunked")

        content_length = headers["content-length"]
        return String.new("", encoding: Encoding::BINARY) unless content_length

        length = content_length.to_i
        return String.new("", encoding: Encoding::BINARY) if length <= 0

        socket.read(length) || String.new("", encoding: Encoding::BINARY)
      end

      def read_chunked_body(socket)
        buffer = String.new("", encoding: Encoding::BINARY)
        loop do
          size_line = socket.gets("\r\n")
          break unless size_line

          size_token = size_line.strip.split(";", 2).first
          chunk_size = size_token.to_i(16)
          if chunk_size <= 0
            consume_trailers(socket)
            break
          end

          chunk = socket.read(chunk_size)
          buffer << chunk if chunk
          socket.read(2)
        end
        buffer
      end

      def consume_trailers(socket)
        while (line = socket.gets("\r\n"))
          break if line.chomp("\r\n").empty?
        end
      end

      def build_env(method, target, protocol, headers, body)
        path, query = split_target(target)
        server_name, server_port = extract_host_port(headers["host"])

        env = {
          "REQUEST_METHOD" => method.upcase,
          "SCRIPT_NAME" => "",
          "PATH_INFO" => path,
          "QUERY_STRING" => query,
          "REQUEST_URI" => target,
          "SERVER_NAME" => server_name,
          "SERVER_PORT" => server_port,
          "SERVER_PROTOCOL" => protocol,
          "rack.version" => [1, 3],
          "rack.url_scheme" => "http",
          "rack.input" => StringIO.new(body),
          "rack.errors" => @errors,
          "rack.multithread" => true,
          "rack.multiprocess" => false,
          "rack.run_once" => false
        }

        assign_header_env(env, headers)
        env
      end

      def split_target(target)
        raw = if target.start_with?("http://", "https://")
                uri = URI.parse(target)
                uri.query ? "#{uri.path}?#{uri.query}" : uri.path
              else
                target
              end
        raw = "/#{raw}" if raw.empty?
        path, query = raw.split("?", 2)
        [path, query.to_s.split("#", 2).first.to_s]
      rescue URI::InvalidURIError
        raw_path, raw_query = target.split("?", 2)
        [raw_path.to_s, raw_query.to_s]
      end

      def extract_host_port(host_header)
        return [@host, @port.to_s] if host_header.nil? || host_header.empty?

        if host_header.start_with?("[")
          host, rest = host_header.split("]", 2)
          port = rest&.start_with?(":") ? rest.delete_prefix(":") : @port.to_s
          ["#{host}]", port]
        elsif host_header.include?(":")
          host, port = host_header.split(":", 2)
          [host, port]
        else
          [host_header, @port.to_s]
        end
      end

      def assign_header_env(env, headers)
        headers.each do |key, value|
          case key
          when "content-type"
            env["CONTENT_TYPE"] = value
          when "content-length"
            env["CONTENT_LENGTH"] = value
          else
            env["HTTP_#{key.upcase.tr("-", "_")}"] = value
          end
        end
      end

      def write_response(socket, status, raw_headers, body, head_only: false)
        headers = normalize_headers(raw_headers)
        no_body = head_only || status < 200 || NO_BODY_STATUSES.include?(status)
        content_type = headers["content-type"].to_s.downcase
        stream = !no_body && (content_type.start_with?("text/event-stream") || !body.is_a?(Array))

        if no_body
          write_head_only(socket, status, headers)
        elsif stream
          write_chunked_response(socket, status, headers, body)
        else
          write_buffered_response(socket, status, headers, body)
        end
      ensure
        body.close if body.respond_to?(:close)
      end

      def write_head_only(socket, status, headers)
        headers["connection"] = "close"
        socket.write(format_head(status, headers))
        socket.flush
      end

      def write_buffered_response(socket, status, headers, body)
        payload = String.new("", encoding: Encoding::BINARY)
        body.each { |chunk| payload << chunk.to_s.b }
        headers.delete("transfer-encoding")
        headers["content-length"] = payload.bytesize.to_s
        headers["connection"] = "close"
        socket.write(format_head(status, headers))
        socket.write(payload)
        socket.flush
      end

      def write_chunked_response(socket, status, headers, body)
        headers.delete("content-length")
        headers["transfer-encoding"] = "chunked"
        headers["connection"] = "close"
        socket.write(format_head(status, headers))
        socket.flush

        body.each do |chunk|
          bytes = chunk.to_s.b
          next if bytes.empty?

          socket.write("#{bytes.bytesize.to_s(16)}\r\n")
          socket.write(bytes)
          socket.write("\r\n")
          socket.flush
        end

        socket.write("0\r\n\r\n")
        socket.flush
      end

      def normalize_headers(raw_headers)
        normalized = {}
        (raw_headers || {}).each do |key, value|
          normalized[key.to_s.downcase] = value
        end
        normalized
      end

      def format_head(status, headers)
        reason = STATUS_TEXT.fetch(status, "OK")
        lines = ["HTTP/1.1 #{status} #{reason}"]
        headers.each do |key, value|
          values = value.is_a?(Array) ? value : value.to_s.split("\n")
          values.each { |entry| lines << "#{key}: #{entry}" }
        end
        "#{lines.join("\r\n")}\r\n\r\n"
      end

      def send_simple_error(socket, status, message)
        body = JSON.generate({ "error" => { "type" => "server_error", "message" => message } })
        headers = { "content-type" => "application/json" }
        write_buffered_response(socket, status, headers, [body])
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
