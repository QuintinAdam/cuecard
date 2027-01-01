# frozen_string_literal: true

require "monitor"

module Cuecard
  class Recorder
    def initialize(max_requests: nil)
      unless max_requests.nil? || (max_requests.is_a?(Integer) && max_requests >= 0)
        raise ArgumentError, "max_requests must be nil or a non-negative Integer"
      end

      @monitor = Monitor.new
      @max_requests = max_requests
      @requests = []
      @tool_calls = []
    end

    def record(request, response: nil)
      @monitor.synchronize do
        @requests << request
        @requests.shift while @max_requests && @requests.size > @max_requests
        record_response_tools(response) if response&.tool_call?
      end
      request
    end

    def record_tool_calls(tool_calls)
      @monitor.synchronize do
        Array(tool_calls).each do |call|
          name = (call[:name] || call["name"]).to_s
          @tool_calls << name unless name.empty?
        end
        cap = @max_requests ? @max_requests * 16 : nil
        @tool_calls.shift while cap && @tool_calls.size > cap
      end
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
      @monitor.synchronize do
        @requests.clear
        @tool_calls.clear
      end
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

    def tool_call_count(name)
      target = name.to_s
      @monitor.synchronize { @tool_calls.count { |called| called == target } }
    end

    def called_tools
      @monitor.synchronize { @tool_calls.uniq }
    end

    private

    def record_response_tools(response)
      response.tool_calls.each do |call|
        name = (call[:name] || call["name"]).to_s
        @tool_calls << name unless name.empty?
      end
      cap = @max_requests ? @max_requests * 16 : nil
      @tool_calls.shift while cap && @tool_calls.size > cap
    end

    def match_value?(matcher, value)
      case matcher
      when Regexp then matcher.match?(value.to_s)
      when String then value.to_s == matcher || value.to_s.include?(matcher)
      when Symbol then value.to_s == matcher.to_s
      when Proc then !!matcher.call(value)
      else matcher == value
      end
    end
  end
end
