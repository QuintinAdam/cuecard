# frozen_string_literal: true

require "io/wait"
require "json"
require "rack"
require "uri"

module Cuecard
  module Server
    module HttpCodec
      MAX_HEADER_BYTES = 64 * 1024
      MAX_HEADER_COUNT = 128
      MAX_BODY_BYTES = 16 * 1024 * 1024

      class RequestError < StandardError
        attr_reader :status

        def initialize(message, status: 400)
          super(message)
          @status = status
        end
      end

      module_function

      def read_line(socket, read_timeout)
        raise RequestError.new("Request timed out", status: 408) unless socket.wait_readable(read_timeout)

        line = socket.gets("\n", MAX_HEADER_BYTES)
        return nil unless line
        raise RequestError.new("Header line too large", status: 431) if
          line.bytesize >= MAX_HEADER_BYTES && !line.end_with?("\n")

        line.delete_suffix("\n").delete_suffix("\r")
      end

      def read_headers(socket, read_timeout)
        headers = {}
        count = 0
        while (line = read_line(socket, read_timeout))
          break if line.empty?

          count += 1
          raise RequestError.new("Too many headers", status: 431) if count > MAX_HEADER_COUNT

          name, value = line.split(":", 2)
          raise RequestError.new("Malformed header line", status: 400) unless name && value

          assign_request_header(headers, name.strip.downcase, value.strip)
        end
        headers
      end

      def assign_request_header(headers, key, cleaned)
        if key == "content-length" && headers.key?(key) && headers[key] != cleaned
          raise RequestError.new("Conflicting Content-Length headers", status: 400)
        end

        sep = key == "cookie" ? "; " : ", "
        headers[key] = headers.key?(key) ? "#{headers[key]}#{sep}#{cleaned}" : cleaned
      end

      def read_body(socket, headers, read_timeout)
        return read_chunked_body(socket, read_timeout) if headers["transfer-encoding"].to_s.downcase.include?("chunked")

        raw_length = headers["content-length"]
        return String.new("", encoding: Encoding::BINARY) unless raw_length
        raise RequestError.new("Invalid Content-Length", status: 400) unless raw_length.match?(/\A\d+\z/)

        length = raw_length.to_i
        raise RequestError.new("Request body too large", status: 413) if length > MAX_BODY_BYTES

        read_exact_bytes(socket, length, read_timeout)
      end

      def read_chunked_body(socket, read_timeout)
        buffer = String.new("", encoding: Encoding::BINARY)
        loop do
          size_line = read_line(socket, read_timeout)
          raise RequestError.new("Truncated chunked request body", status: 400) unless size_line

          size_token = size_line.strip.split(";", 2).first.to_s
          raise RequestError.new("Invalid chunk size", status: 400) unless size_token.match?(/\A\h+\z/)

          chunk_size = size_token.to_i(16)
          if chunk_size.zero?
            consume_trailers(socket, read_timeout)
            break
          end
          raise RequestError.new("Chunked body too large", status: 413) if buffer.bytesize + chunk_size > MAX_BODY_BYTES

          buffer << read_exact_bytes(socket, chunk_size, read_timeout)
          trailer = read_line(socket, read_timeout)
          raise RequestError.new("Malformed chunk terminator", status: 400) unless trailer == ""
        end
        buffer
      end

      def read_exact_bytes(socket, length, read_timeout)
        buffer = String.new("", encoding: Encoding::BINARY)
        while buffer.bytesize < length
          raise RequestError.new("Request timed out", status: 408) unless socket.wait_readable(read_timeout)

          buffer << socket.readpartial(length - buffer.bytesize)
        end
        buffer
      rescue EOFError
        raise RequestError.new("Truncated request body", status: 400)
      end

      def consume_trailers(socket, read_timeout)
        while (line = read_line(socket, read_timeout))
          break if line.empty?
        end
      end

      def split_target(target)
        raw = if target.start_with?("http://", "https://")
                uri = URI.parse(target)
                path_part = uri.path.to_s.empty? ? "/" : uri.path
                uri.query ? "#{path_part}?#{uri.query}" : path_part
              else
                target.split("#", 2).first.to_s
              end
        raw = "/#{raw}" if raw.empty?
        path, query = raw.split("?", 2)
        [path.empty? ? "/" : path, query.to_s.split("#", 2).first.to_s]
      rescue URI::InvalidURIError
        raw_path, raw_query = target.split("#", 2).first.to_s.split("?", 2)
        [raw_path.to_s.empty? ? "/" : raw_path.to_s, raw_query.to_s]
      end

      def extract_host_port(host_header, default_host, default_port)
        return [default_host, default_port.to_s] if host_header.nil? || host_header.empty?

        if host_header.start_with?("[")
          return [host_header, default_port.to_s] unless host_header.include?("]")

          host, rest = host_header.split("]", 2)
          ["#{host}]", rest&.start_with?(":") ? rest.delete_prefix(":") : default_port.to_s]
        elsif host_header.include?(":")
          host_header.split(":", 2)
        else
          [host_header, default_port.to_s]
        end
      end

      def format_head(status, headers)
        reason = Rack::Utils::HTTP_STATUS_CODES.fetch(status, status == 529 ? "Overloaded" : "")
        status_line = reason.empty? ? "HTTP/1.1 #{status}" : "HTTP/1.1 #{status} #{reason}"
        lines = [status_line]
        headers.each do |key, value|
          safe_key = key.to_s.gsub(/[\r\n]+/, "")
          values = value.is_a?(Array) ? value : [value]
          values.each { |entry| lines << "#{safe_key}: #{entry.to_s.gsub(/[\r\n]+/, " ")}" }
        end
        "#{lines.join("\r\n")}\r\n\r\n"
      end
    end
  end
end
