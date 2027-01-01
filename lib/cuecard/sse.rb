# frozen_string_literal: true

require "json"

module Cuecard
  module SSE
    module_function

    def frame(data, event: nil)
      payload = data.is_a?(String) ? data : JSON.generate(data)
      if event
        "event: #{event}\ndata: #{payload}\n\n"
      else
        "data: #{payload}\n\n"
      end
    end

    def split_chunks(text, count: 3)
      str = text.to_s
      return [str] if str.empty? || count <= 1 || str.length < count

      chunk_size = (str.length / count.to_f).ceil
      str.chars.each_slice(chunk_size).map(&:join)
    end

    class StreamBody
      def initialize(frames, delay: 0.0)
        @frames = frames
        @delay = delay.to_f
      end

      def each(&block)
        return enum_for(:each) unless block

        per_frame_delay = if @delay.positive? && @frames.size.positive?
                            @delay / @frames.size
                          else
                            0.0
                          end

        @frames.each do |frame|
          sleep(per_frame_delay) if per_frame_delay.positive?
          yield(frame)
        end
      end

      def to_s
        @frames.join
      end
    end
  end
end
