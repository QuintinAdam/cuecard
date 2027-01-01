# frozen_string_literal: true

module Cuecard
  class Configuration
    attr_accessor :seed, :delay, :state_dir, :log, :auto_call_tools,
                  :max_recorded_requests, :real_call_guard, :stream_chunks,
                  :api_key, :prefer_examples
    attr_reader :providers

    def initialize
      @seed = 42
      @delay = 0.0
      @state_dir = nil
      @log = nil
      @auto_call_tools = false
      @max_recorded_requests = nil
      @real_call_guard = true
      @stream_chunks = 3
      @api_key = "cuecard-test-key"
      @prefer_examples = false
      @providers = []
    end

    def dup_for_app
      copy = dup
      copy.instance_variable_set(:@providers, @providers.dup)
      copy
    end
  end
end
