# frozen_string_literal: true

require "monitor"

module Cuecard
  class FaultInjector
    def initialize(state_dir: nil)
      @monitor = Monitor.new
      @state_dir = state_dir
      @queue = []
    end

    def state_dir
      @monitor.synchronize { @state_dir }
    end

    def state_dir=(dir)
      @monitor.synchronize { @state_dir = dir }
    end

    def overload_next!(count = 1, retry_after: nil, message: nil)
      validate_retry_after!(retry_after)
      enqueue_count(count) do
        { kind: :overload, retry_after: retry_after, message: message }
      end
    end

    def rate_limit_next!(count = 1, retry_after: 2, message: nil)
      validate_retry_after!(retry_after)
      enqueue_count(count) do
        { kind: :rate_limit, retry_after: retry_after, message: message }
      end
    end

    def fail_next!(status = 400, message = "Cuecard injected failure", type: nil, code: nil, count: 1, retry_after: nil)
      http_status = status.to_i
      raise ArgumentError, "status must be between 100 and 599" unless (100..599).cover?(http_status)

      validate_retry_after!(retry_after)
      enqueue_count(count) do
        {
          kind: :custom,
          status: http_status,
          message: message.to_s,
          type: type,
          code: code,
          retry_after: retry_after
        }
      end
    end

    def next_fault
      queued = @monitor.synchronize { @queue.shift }
      return queued if queued

      read_flag_fault
    end

    def current_delay(default_delay)
      dir = state_dir
      return safe_delay(default_delay) unless dir

      delay_path = File.join(dir, "delay")
      return safe_delay(default_delay) unless File.file?(delay_path)

      raw = read_utf8(delay_path).strip
      return safe_delay(default_delay) if raw.empty?

      value = Float(raw)
      return safe_delay(default_delay) unless value.finite?

      value.negative? ? 0.0 : value
    rescue ArgumentError, Errno::ENOENT, Errno::EACCES, Errno::EISDIR
      safe_delay(default_delay)
    end

    def clear!
      @monitor.synchronize { @queue.clear }
    end

    def pending_count
      @monitor.synchronize { @queue.size }
    end

    private

    def safe_delay(value)
      num = Float(value)
      num.finite? && num.positive? ? num : 0.0
    rescue ArgumentError, TypeError
      0.0
    end

    def validate_retry_after!(retry_after)
      return if retry_after.nil?

      num = Float(retry_after)
      raise ArgumentError, "retry_after must be a finite non-negative number" unless num.finite? && num >= 0
    rescue TypeError
      raise ArgumentError, "retry_after must be a finite non-negative number"
    end

    def enqueue_count(count)
      n = count.to_i
      return if n <= 0

      @monitor.synchronize do
        n.times { @queue << yield }
      end
    end

    def read_flag_fault
      dir = state_dir
      return nil unless dir && File.directory?(dir)

      fail_fault = read_fail_flag(dir)
      return fail_fault if fail_fault

      busy_fault = decrement_flag(File.join(dir, "busy"))
      return { kind: :overload, message: "Cuecard overload flag (busy)" } if busy_fault

      rl = decrement_rate_limit_flag(File.join(dir, "rate_limit"))
      return { kind: :rate_limit, retry_after: rl[:retry_after], message: "Cuecard rate limit flag" } if rl

      nil
    end

    def read_fail_flag(dir)
      path = File.join(dir, "fail")
      return nil unless File.file?(path)

      content = read_utf8(path).strip
      message = content.empty? ? "Cuecard failure flag (fail exists)" : content
      { kind: :fail, status: 400, message: message }
    rescue Errno::ENOENT, Errno::EACCES, Errno::EISDIR
      nil
    end

    def decrement_flag(path)
      decrement_with_lock(path) do |raw|
        count = raw.empty? ? 1 : raw.to_i
        if count <= 0
          [:delete, nil]
        elsif count == 1
          [:delete, true]
        else
          ["#{count - 1}\n", true]
        end
      end
    end

    def decrement_rate_limit_flag(path)
      decrement_with_lock(path) do |raw|
        count_str, retry_str = raw.split(":", 2)
        count = count_str.to_s.strip.empty? ? 1 : count_str.to_i
        retry_after = parse_retry_after_flag(retry_str)
        if count <= 0
          [:delete, nil]
        elsif count == 1
          [:delete, { retry_after: retry_after }]
        else
          ["#{count - 1}:#{retry_after}\n", { retry_after: retry_after }]
        end
      end
    end

    def parse_retry_after_flag(raw)
      str = raw.to_s.strip
      return 2 if str.empty?

      val = Float(str)
      return 2 unless val.finite? && val >= 0

      val == val.to_i ? val.to_i : val
    rescue ArgumentError
      2
    end

    def decrement_with_lock(path)
      @monitor.synchronize do
        return nil unless File.file?(path)

        result = nil
        File.open(path, File::RDWR) do |file|
          file.flock(File::LOCK_EX)
          return nil unless same_file?(path, file)

          raw = file.read.to_s.encode(Encoding::UTF_8, invalid: :replace, undef: :replace).strip
          next_value, result = yield(raw)
          if next_value == :delete
            # Delete while holding LOCK_EX so another process cannot read the expiring count
            # or lose a newly created replacement file.
            File.delete(path)
          else
            file.rewind
            file.write(next_value)
            file.truncate(next_value.bytesize)
            file.flush
          end
        end
        result
      end
    rescue Errno::ENOENT, Errno::EACCES, Errno::EISDIR
      nil
    end

    def same_file?(path, file)
      return false unless File.file?(path)

      current = File.stat(path)
      opened = file.stat
      current.dev == opened.dev && current.ino == opened.ino
    end

    def read_utf8(path)
      File.binread(path).force_encoding(Encoding::UTF_8).scrub
    end
  end
end
