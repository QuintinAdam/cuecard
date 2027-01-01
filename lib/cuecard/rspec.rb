# frozen_string_literal: true

require_relative "../cuecard"
require_relative "guard"
require_relative "harness"

module Cuecard
  module RSpec
    def self.included(base)
      base.before(:each) do
        @_cuecard_previous_guard = Guard.enabled?
        cuecard.reset!
        cuecard.mount!
        Guard.enable! if Cuecard.config.real_call_guard
      end

      base.after(:each) do
        cuecard.reset!
        cuecard.unmount!
      ensure
        if defined?(@_cuecard_previous_guard) && !@_cuecard_previous_guard.nil?
          @_cuecard_previous_guard ? Guard.enable! : Guard.disable!
          @_cuecard_previous_guard = nil
        end
      end
    end

    def cuecard
      @cuecard ||= Harness.new
    end

    def have_received_llm_request
      RequestMatcher.new
    end

    def have_called_llm_tool(tool_name)
      ToolMatcher.new(tool_name)
    end

    class RequestMatcher
      def initialize
        @filters = {}
        @expected_count = nil
        @min_count = nil
      end

      def times(count)
        @expected_count = count
        @min_count = nil
        self
      end

      def once
        times(1)
      end

      def twice
        times(2)
      end

      def at_least(count)
        @min_count = count
        @expected_count = nil
        self
      end

      def with_provider(provider)
        @filters[:provider] = provider
        self
      end

      def with_model(model)
        @filters[:model] = model
        self
      end

      def with_prompt(prompt)
        @filters[:prompt] = prompt
        self
      end

      def with_tool(tool)
        @filters[:tool] = tool
        self
      end

      def with_endpoint(endpoint)
        @filters[:endpoint] = endpoint
        self
      end

      def matches?(actual)
        @actual = actual
        @matches = actual.where(**@filters)
        count_satisfied?(@matches.size)
      end

      def description
        "have received #{expected_phrase}#{filter_phrase}"
      end

      def failure_message
        "expected Cuecard to have received #{expected_phrase}#{filter_phrase}, " \
          "but got #{@matches.size}.\n" \
          "Recorded requests: #{@actual.format_requests}"
      end

      def failure_message_when_negated
        "expected Cuecard not to have received #{expected_phrase}#{filter_phrase}, " \
          "but got #{@matches.size}.\n" \
          "Matching requests: #{@actual.format_requests(@matches)}"
      end

      private

      def count_satisfied?(count)
        if @expected_count
          count == @expected_count
        elsif @min_count
          count >= @min_count
        else
          count.positive?
        end
      end

      def expected_phrase
        if @expected_count
          "#{@expected_count} LLM request(s)"
        elsif @min_count
          "at least #{@min_count} LLM request(s)"
        else
          "an LLM request"
        end
      end

      def filter_phrase
        return "" if @filters.empty?

        " matching #{@filters.map { |k, v| "#{k}=#{v.inspect}" }.join(", ")}"
      end
    end

    class ToolMatcher
      def initialize(tool_name)
        @tool_name = tool_name
        @expected_count = nil
      end

      def times(count)
        @expected_count = count
        self
      end

      def once
        times(1)
      end

      def twice
        times(2)
      end

      def matches?(actual)
        @actual = actual
        @count = actual.tool_call_count(@tool_name)
        @expected_count ? @count == @expected_count : @count.positive?
      end

      def description
        count_label = @expected_count ? " #{@expected_count} time(s)" : ""
        "have called LLM tool #{@tool_name.inspect}#{count_label}"
      end

      def failure_message
        count_label = @expected_count ? " #{@expected_count} time(s)" : " at least once"
        "expected Cuecard to have called LLM tool #{@tool_name.inspect}#{count_label}, " \
          "but got #{@count}.\n" \
          "Called tools: #{called_tools_summary}\n" \
          "Recorded requests: #{@actual.format_requests}"
      end

      def failure_message_when_negated
        count_label = @expected_count ? " #{@expected_count} time(s)" : ""
        "expected Cuecard not to have called LLM tool #{@tool_name.inspect}#{count_label}, " \
          "but got #{@count}.\n" \
          "Called tools: #{called_tools_summary}\n" \
          "Recorded requests: #{@actual.format_requests}"
      end

      private

      def called_tools_summary
        tools = @actual.called_tools
        tools.empty? ? "(none)" : tools.join(", ")
      end
    end
  end
end
