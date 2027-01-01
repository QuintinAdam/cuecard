# frozen_string_literal: true

require "json"

module Cuecard
  module SSE
    module_function

    def frame(data, event: nil, id: nil, retry_ms: nil)
      raw = data.is_a?(String) ? data : JSON.generate(data)
      payload = raw.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
      lines = []
      lines << "event: #{sanitize_field(event)}" unless event.nil? || event.to_s.empty?
      lines << "id: #{sanitize_field(id)}" unless id.nil?
      lines << "retry: #{retry_ms.to_i}" unless retry_ms.nil?
      payload.split(/\r\n|\r|\n/, -1).each do |line|
        lines << "data: #{line}"
      end
      "#{lines.join("\n")}\n\n"
    end

    def comment(text = "keepalive")
      safe = sanitize_field(text)
      ": #{safe}\n\n".encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
    end

    def split_chunks(text, count: 3)
      str = text.to_s.encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
      target = count.nil? ? 1 : count.to_i
      return [str] if str.empty? || target <= 1 || str.length < target

      chunk_size = (str.length / target.to_f).ceil
      str.chars.each_slice(chunk_size).map(&:join)
    end

    def sanitize_field(value)
      value.to_s.encode(Encoding::UTF_8, invalid: :replace, undef: :replace).gsub(/[\r\n]+/, " ")
    end

    class StreamBody
      def initialize(frames, delay: 0.0)
        @frames = Array(frames).map(&:dup).freeze
        d = delay.to_f
        @delay = d.finite? && d.positive? ? d : 0.0
      end

      def each(&block)
        return enum_for(:each) unless block

        per_frame_delay = if @delay.positive? && @frames.size.positive?
                            @delay / @frames.size
                          else
                            0.0
                          end

        @frames.each_with_index do |frame, idx|
          sleep(per_frame_delay) if per_frame_delay.positive? && idx.positive?
          yield(frame)
        end
      end

      def close; end

      def to_s
        @frames.join
      end
    end
  end
end
