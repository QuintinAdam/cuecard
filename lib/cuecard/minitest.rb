# frozen_string_literal: true

require_relative "../cuecard"
require_relative "guard"
require_relative "harness"

module Cuecard
  module Minitest
    def setup
      super
      @_cuecard_previous_guard = Guard.enabled?
      cuecard.reset!
      cuecard.mount!
      Guard.enable! if Cuecard.config.real_call_guard
    end

    def teardown
      cuecard.reset!
      cuecard.unmount!
      restore_cuecard_guard!
    ensure
      super
    end

    def cuecard
      @cuecard ||= Harness.new
    end

    def assert_llm_called(times: nil, provider: nil, model: nil, prompt: nil, tool: nil, endpoint: nil)
      filters = { provider: provider, model: model, prompt: prompt, tool: tool, endpoint: endpoint }
      matches = cuecard.where(**filters)
      desc = describe_llm_filters(filters)

      if times.nil?
        assert(
          !matches.empty?,
          "Expected at least 1 LLM request#{desc}, got 0.\nRecorded requests: #{cuecard.format_requests}"
        )
      else
        assert_equal(
          times,
          matches.size,
          "Expected #{times} LLM request(s)#{desc}, got #{matches.size}.\n" \
          "Recorded requests: #{cuecard.format_requests}"
        )
      end
    end

    def assert_llm_not_called(provider: nil, model: nil, prompt: nil, tool: nil, endpoint: nil)
      filters = { provider: provider, model: model, prompt: prompt, tool: tool, endpoint: endpoint }
      matches = cuecard.where(**filters)
      desc = describe_llm_filters(filters)

      assert(
        matches.empty?,
        "Expected no LLM requests#{desc}, got #{matches.size}: #{cuecard.format_requests(matches)}"
      )
    end

    def assert_llm_tool_called(tool_name, times: nil)
      count = cuecard.tool_call_count(tool_name)
      tools_seen = cuecard.called_tools.empty? ? "(none)" : cuecard.called_tools.join(", ")

      if times.nil?
        assert(
          count.positive?,
          "Expected LLM tool #{tool_name.inspect} to be called, but it was not.\n" \
          "Called tools: #{tools_seen}\nRecorded requests: #{cuecard.format_requests}"
        )
      else
        assert_equal(
          times,
          count,
          "Expected LLM tool #{tool_name.inspect} to be called #{times} time(s), got #{count}.\n" \
          "Called tools: #{tools_seen}\nRecorded requests: #{cuecard.format_requests}"
        )
      end
    end

    private

    def restore_cuecard_guard!
      return unless defined?(@_cuecard_previous_guard) && !@_cuecard_previous_guard.nil?

      @_cuecard_previous_guard ? Guard.enable! : Guard.disable!
      @_cuecard_previous_guard = nil
    end

    def describe_llm_filters(filters)
      active = filters.compact
      return "" if active.empty?

      " matching #{active.map { |k, v| "#{k}=#{v.inspect}" }.join(", ")}"
    end
  end
end
