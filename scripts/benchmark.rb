#!/usr/bin/env ruby
# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)

require "cuecard"
require "rack"
require "webmock"
require "net/http"
require "json"
require "uri"

ITERATIONS = Integer(ENV.fetch("ITERATIONS", "1000"))
raise ArgumentError, "ITERATIONS must be at least 1 (got #{ITERATIONS})" unless ITERATIONS >= 1

WebMock.enable!
app = Cuecard::App.new(delay: 0, seed: 42, log: nil, max_recorded_requests: 500)
WebMock.stub_request(:post, %r{\Ahttps://api\.anthropic\.com/v1/messages}).to_rack(app)

uri = URI("https://api.anthropic.com/v1/messages")
payload = JSON.generate(
  model: "claude-sonnet-4-6",
  max_tokens: 128,
  messages: [{ role: "user", content: "Benchmark structured output synthesis" }],
  output_config: {
    format: {
      type: "json_schema",
      schema: {
        type: "object",
        properties: {
          title: { type: "string" },
          priority: { type: "integer", minimum: 1, maximum: 5 },
          tags: { type: "array", minItems: 2, items: { type: "string" } },
          email: { type: "string", format: "email" }
        },
        required: %w[title priority tags email]
      }
    }
  }
)

headers = { "content-type" => "application/json", "x-api-key" => "cuecard-bench" }

# Warm up
warmup = Net::HTTP.post(uri, payload, headers)
raise "Warm-up failed with status #{warmup.code}" unless warmup.code == "200"

app.recorder.clear!

started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
ITERATIONS.times do
  res = Net::HTTP.post(uri, payload, headers)
  raise "Unexpected status #{res.code}" unless res.code == "200"
end
elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

ms_per_call = (elapsed / ITERATIONS) * 1000.0
calls_per_sec = ITERATIONS / elapsed

puts format("Cuecard in-process benchmark (%d WebMock .to_rack calls):", ITERATIONS)
puts format("  Total time:   %.3fs", elapsed)
puts format("  Latency/call: %.3f ms", ms_per_call)
puts format("  Throughput:   %.0f calls/s", calls_per_sec)
puts "  API spend:    $0.00"
