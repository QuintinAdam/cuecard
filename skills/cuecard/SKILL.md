---
name: cuecard
description: Test AI features locally with zero token spend using Cuecard in Minitest, RSpec, RubyLLM, and local dev servers with live fault-injection flags.
---

# Testing AI Features with Cuecard

Use **Cuecard** whenever writing tests or doing local development against Anthropic, OpenAI, Google Gemini, or RubyLLM endpoints without spending API tokens or hitting live networks.

## 1. Minitest (In-Process, Zero Ports)

Mount Cuecard in-process via WebMock using `Cuecard::Minitest`. No HTTP server or background process is needed.

```ruby
require "cuecard/minitest"

class SummaryServiceTest < Minitest::Test
  include Cuecard::Minitest

  def test_structured_output
    cuecard.on_schema("Summary") do |_req|
      Cuecard.json("headline" => "Quarterly update", "points" => ["Shipped v1"])
    end

    result = SummaryService.call("Notes...")
    assert_equal "Quarterly update", result["headline"]
    assert_cuecard_requested(prompt: "Notes...")
  end

  def test_rate_limit_recovery
    cuecard.faults.rate_limit_next!(1, retry_after: 1)
    # Exercise retry logic here
  end
end
```

## 2. RSpec (In-Process)

Include `Cuecard::RSpec` to get the same in-process harness plus idiomatic matchers.

```ruby
require "cuecard/rspec"

RSpec.describe SummaryService do
  include Cuecard::RSpec

  it "calls the lookup tool" do
    cuecard.on_tool("lookup_order") do |_req|
      Cuecard.tool_call("lookup_order", { "order_id" => "ord_42" })
    end

    described_class.call("Where is order 42?")
    expect(cuecard.recorder.called_tools).to include("lookup_order")
  end
end
```

## 3. RubyLLM

Route RubyLLM through Cuecard in tests or dev:

```ruby
require "cuecard/integrations/ruby_llm"

Cuecard.configure_ruby_llm!(base_url: "http://127.0.0.1:4700")
```

## 4. Dev CLI Server

Run the standalone HTTP server for Rails, Sidekiq, Playwright/Capybara, `curl`, or parallel git worktrees:

```bash
bundle exec cuecard --port 4700 --delay 0.0 --state-dir tmp/cuecard
```

Useful flags:
- `-p`, `--port PORT` (env: `CUECARD_PORT`, default: `4700`)
- `-H`, `--host HOST` (env: `CUECARD_HOST`, default: `127.0.0.1`)
- `-d`, `--delay SECONDS` (env: `CUECARD_DELAY`, default: `0.0`)
- `-s`, `--state-dir DIR` (env: `CUECARD_STATE_DIR`, default: `tmp/cuecard`)
- `-c`, `--config PATH` (default: `config/cuecard.rb` if present)
- `--seed SEED` (deterministic schema synthesis seed)
- `--server auto|puma|webrick|simple` (auto selects Puma → WEBrick → stdlib TCPServer)
- `--auto-call-tools` (call first tool automatically when no responder matches)
- `--max-requests N` (default: `500`)
- `-q`, `--quiet`

Point your app at the server via env vars:

```bash
ANTHROPIC_BASE_URL=http://127.0.0.1:4700
OPENAI_BASE_URL=http://127.0.0.1:4700/v1
GEMINI_API_BASE=http://127.0.0.1:4700
```

Inspect or clear recorded requests over HTTP:

```bash
curl http://127.0.0.1:4700/health
curl http://127.0.0.1:4700/_cuecard/requests
curl -X DELETE http://127.0.0.1:4700/_cuecard/requests
```

## 5. Live Fault-Injection Flag Files

Toggle faults and latency on a running server without restarting it by writing files inside `--state-dir` (default `tmp/cuecard`):

| File | Effect |
| --- | --- |
| `touch tmp/cuecard/fail` | Returns HTTP `400` until deleted (file contents become the error message) |
| `echo 2 > tmp/cuecard/busy` | Returns overload (`529`/`503`) for the next 2 requests, auto-decrementing to deletion |
| `echo 2:5 > tmp/cuecard/rate_limit` | Returns HTTP `429` with `retry-after: 5` for the next 2 requests, auto-decrementing |
| `echo 1.5 > tmp/cuecard/delay` | Overrides response delay to `1.5s` while the file exists |

Remove the files to return to normal immediately.

## 6. Real-Call Guard

Cuecard enables `real_call_guard` by default so tests never accidentally hit live Anthropic, OpenAI, or Google Gemini APIs. Keep `REAL_LLM=0` in local env files and CI. Only opt into live calls explicitly when running manual prompt-quality evaluations.
