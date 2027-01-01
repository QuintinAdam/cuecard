# frozen_string_literal: true

require "monitor"

module Cuecard
  class Recorder
    def initialize(max_requests: nil)
      @monitor = Monitor.new
      @max_requests = max_requests
      @requests = []
    end

    def record(request)
      @monitor.synchronize do
        @requests << request
        @requests.shift while @max_requests && @requests.size > @max_requests
      end
      request
    end

    def requests
      @monitor.synchronize { @requests.dup }
    end

    def last_request
      @monitor.synchronize { @requests.last }
    end

    def size
      @monitor.synchronize { @requests.size }
    end

    def clear!
      @monitor.synchronize { @requests.clear }
    end

    def where(provider: nil, model: nil, prompt: nil, tool: nil, endpoint: nil)
      requests.select do |req|
        next false if provider && req.provider != provider.to_sym
        next false if endpoint && req.endpoint != endpoint.to_sym
        next false if model && !match_value?(model, req.model)
        next false if prompt && !match_value?(prompt, req.prompt_text)
        next false if tool && !req.tool_names.include?(tool.to_s)

        true
      end
    end

    def called_tools
      requests.flat_map(&:tool_names).uniq
    end

    private

    def match_value?(matcher, value)
      case matcher
      when Regexp then matcher.match?(value.to_s)
      when String then value.to_s == matcher || value.to_s.include?(matcher)
      when Proc then !!matcher.call(value)
      else matcher == value
      end
    end
  end
end
