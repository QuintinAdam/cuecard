# frozen_string_literal: true

require_relative "test_helper"

class ThreadSafetyTest < Minitest::Test
  def test_concurrent_requests_record_without_race_conditions
    app = Cuecard::App.new(delay: 0, seed: 99, log: nil)
    payload = JSON.generate(
      model: "claude-sonnet-4-6",
      max_tokens: 64,
      messages: [{ role: "user", content: "Concurrent ping" }],
      output_config: {
        format: {
          type: "json_schema",
          schema: { type: "object", properties: { ok: { type: "boolean" }, label: { type: "string" } } }
        }
      }
    )

    threads = Array.new(16) do
      Thread.new do
        10.times do
          env = Rack::MockRequest.env_for(
            "/v1/messages",
            method: "POST",
            input: payload,
            "CONTENT_TYPE" => "application/json"
          )
          status, = app.call(env)
          assert_equal 200, status
        end
      end
    end

    threads.each(&:join)
    assert_equal 160, app.recorder.size
  end

  def test_concurrent_busy_flag_counts_down_atomically
    Dir.mktmpdir("cuecard-busy-race") do |dir|
      flag = File.join(dir, "busy")
      File.write(flag, "10\n")
      injector = Cuecard::FaultInjector.new(state_dir: dir)

      results = []
      mutex = Mutex.new
      threads = Array.new(24) do
        Thread.new do
          fault = injector.next_fault
          mutex.synchronize { results << fault } if fault
        end
      end
      threads.each(&:join)

      assert_equal 10, results.size
      assert(results.all? { |fault| fault[:kind] == :overload })
      refute_path_exists flag
    end
  end
end
