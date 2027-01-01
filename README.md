<p align="center">
  <img src="docs/hero-banner.png" alt="Cuecard — Schema-Aware Local Mock LLM Server & Test Harness for Ruby & Rails" width="100%">
</p>

<h1 align="center">Cuecard</h1>

<p align="center">
  <strong><em>Mock LLMs on cue. Zero tokens. Pure Rack.</em></strong>
</p>

<p align="center">
  <a href="https://github.com/QuintinAdam/cuecard/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/QuintinAdam/cuecard/actions/workflows/ci.yml/badge.svg"></a>
  <a href="https://github.com/QuintinAdam/cuecard/actions/workflows/codeql.yml"><img alt="CodeQL" src="https://github.com/QuintinAdam/cuecard/actions/workflows/codeql.yml/badge.svg"></a>
  <a href="https://securityscorecards.dev/viewer/?uri=github.com/QuintinAdam/cuecard"><img alt="OpenSSF Scorecard" src="https://api.securityscorecards.dev/projects/github.com/QuintinAdam/cuecard/badge"></a>
  <a href="https://rubygems.org/gems/cuecard"><img alt="RubyGems" src="https://img.shields.io/badge/gem-cuecard_0.1.0-E63946?style=flat-square"></a>
  <img alt="Ruby 3.2+" src="https://img.shields.io/badge/Ruby-3.2%2B-171A21?style=flat-square">
  <img alt="1 Runtime Dependency" src="https://img.shields.io/badge/runtime_deps-1_(rack)-10B981?style=flat-square">
  <img alt="MIT License" src="https://img.shields.io/badge/license-MIT-2563EB?style=flat-square">
</p>

<p align="center">
  Schema-aware local mock LLM server and testing harness for <strong>Ruby &amp; Rails</strong> — one tiny, zero-Rails Rack engine that reads every incoming JSON Schema and tool definition on the fly and synthesizes valid, deterministic replies across <strong>Anthropic</strong>, <strong>OpenAI</strong>, <strong>Google Gemini</strong>, and <strong>RubyLLM</strong>.
</p>

<p align="center">
  <a href="https://quintinadam.github.io/cuecard/guide/"><strong>Guide Hub</strong></a> ·
  <a href="docs/wiki/Home.md"><strong>Wiki</strong></a> ·
  <a href="#60-second-quick-start"><strong>Quick Start</strong></a> ·
  <a href="#provider-matrix"><strong>Providers</strong></a> ·
  <a href="#live-dev-fault-injection"><strong>Live Faults</strong></a> ·
  <a href="docs/ROADMAP.md"><strong>Roadmap</strong></a>
</p>

---

## Demo Walkthrough

<p align="center">
  <img src="docs/promo/cuecard-preview.gif" alt="Cuecard 30-second demo preview" width="880">
  <br>
  <sub><b>30s Launch Demo</b> — In-process Minitest &amp; RSpec in &lt;0.5s, live <code>busy</code> flag recovery, and SSE streaming (<a href="docs/promo/cuecard-demo.mp4">watch full 1080p MP4</a>)</sub>
</p>

## Showcase Gallery

<table>
  <tr>
    <td align="center" width="33.3%">
      <img src="docs/screenshots/minitest-rspec.png" alt="Minitest, RSpec, and Benchmark Output" width="100%"><br>
      <sub><b>In-Process Tests</b> · 0.268 ms/call &amp; $0.00</sub>
    </td>
    <td align="center" width="33.3%">
      <img src="docs/screenshots/live-faults.png" alt="Live Dev Fault Injection Recovery" width="100%"><br>
      <sub><b>Live Fault Flags</b> · No Restart Required</sub>
    </td>
    <td align="center" width="33.3%">
      <img src="docs/screenshots/sse-streaming.png" alt="Authentic Multi-Provider SSE Streaming" width="100%"><br>
      <sub><b>Authentic SSE</b> · Anthropic · OpenAI · Gemini</sub>
    </td>
  </tr>
</table>

---

## Why Cuecard?

Teams building AI features in Ruby and Rails usually get stuck choosing between **burning real API tokens** (and leaking sensitive payloads) in dev/CI, or maintaining **brittle hardcoded HTTP stubs** that break every time a JSON Schema or tool definition changes.

- **One engine, two modes:**
  - **Minitest & RSpec (in-process, zero ports):** Mounts directly into WebMock via `.to_rack` at **~0.27 ms/call** (`3,735 calls/s` measured across 1,000 structured-output calls).
  - **Dev server & parallel worktrees (HTTP):** Runs the exact same `Cuecard::App` via `bundle exec cuecard --port 4700` with realistic latency, live SSE streaming, and atomic filesystem fault-injection flags usable by Rails, Sidekiq, Playwright, `curl`, Node, or Python.
- **Zero Rails in core:** `rack >= 2.2, < 4.0` is the **sole runtime dependency**. Compatible with Rack 2 & Rack 3 and Ruby 3.2–4.0.
- **Schema-aware by default:** Synthesizes valid, seeded deterministic JSON directly from `type`, `properties`, `required`, `items` (incl. `false` & tuples), `prefixItems`, `const`, `enum`, `$ref`/`$defs`/`definitions` (with cycle protection & sibling keywords), `anyOf`/`oneOf`/`allOf` (constraint intersections), `minItems`/`maxItems`/`uniqueItems`, `minimum`/`maximum`/`exclusiveMinimum`/`exclusiveMaximum`/`multipleOf`, `minLength`/`maxLength`, `format` (`email`, `uri`, `date`, `time`, `date-time`, `duration`, `uuid`, `ipv4`, `ipv6`, `hostname`, `byte`, `json-pointer`, `regex`), and Gemini uppercase OpenAPI 3.03 types.
- **Real-API safety guard:** Blocks accidental unstubbed `Net::HTTP` calls to `api.anthropic.com`, `api.openai.com`, and `generativelanguage.googleapis.com` in tests unless explicitly opted in with `REAL_LLM=1`.

---

## 60-Second Quick Start

```ruby
# Gemfile
gem "cuecard", group: %i[development test]
```

Or in a Rails app:

```bash
bundle add cuecard --group development,test
bin/rails generate cuecard:install
```

### Minitest (`include Cuecard::Minitest`)

```ruby
require "cuecard/minitest"
require "anthropic"

class SummaryServiceTest < Minitest::Test
  include Cuecard::Minitest

  def test_retries_on_overload_and_validates_schema
    cuecard.overload_next!(1)
    cuecard.on_prompt(/urgent/i) { { priority: "high", summary: "Escalated ticket" } }

    result = SummaryService.call("Urgent: checkout failed")

    assert_equal "high", result.priority
    assert_llm_called times: 2, provider: :anthropic, model: /sonnet/
  end
end
```

### RSpec (`include Cuecard::RSpec`)

```ruby
require "cuecard/rspec"

RSpec.describe OrderAssistant do
  include Cuecard::RSpec

  it "handles rate limits and invokes lookup_order" do
    cuecard.rate_limit_next!(1, retry_after: 1)
    cuecard.on_tool("lookup_order") { Cuecard.tool_call("lookup_order", order_id: "ORD-42") }

    described_class.call("Where is order ORD-42?")

    expect(cuecard).to have_received_llm_request.times(2).with_provider(:anthropic).with_model(/sonnet/)
    expect(cuecard).to have_called_llm_tool("lookup_order").once
  end
end
```

### `RubyLLM` (1-Line Setup)

```ruby
# In-process test mode (zero ports, max_retries: 0, model_registry_file: nil)
Cuecard.configure_ruby_llm!

# Point at a running dev server
Cuecard.configure_ruby_llm!(url: "http://127.0.0.1:4700")

# Isolated context for parallel tests (never mutates global RubyLLM.config)
ctx = Cuecard.ruby_llm_context
msg = ctx.chat(model: "claude-sonnet-4-6", provider: :anthropic, assume_model_exists: true)
         .with_schema(SummarySchema)
         .ask("Summarize this ticket")
msg.parsed # => { "priority" => "high", "summary" => "alpha" }
```

### Live Dev Fault Injection

Start the local server (auto-selects **Puma** → **WEBrick** → built-in zero-gem stdlib HTTP/1.1):

```bash
bundle exec cuecard --port 4700 --delay 1.5 --state-dir tmp/cuecard --config config/cuecard.rb
```

Toggle faults live without restarting:

```bash
touch tmp/cuecard/fail               # HTTP 400 until deleted
echo 2 > tmp/cuecard/busy            # Next 2 calls return 529/503, then auto-deletes
echo 1:5 > tmp/cuecard/rate_limit    # Next call returns 429 + Retry-After: 5, then auto-deletes
echo 8 > tmp/cuecard/delay           # Live-adjust simulated latency to 8 seconds
```

Inspect or reset recorded requests from outside Ruby (handy for Playwright/Capybara):

```bash
curl http://127.0.0.1:4700/health
curl http://127.0.0.1:4700/_cuecard/requests
curl -X DELETE http://127.0.0.1:4700/_cuecard/requests
```

---

## Architecture

<p align="center">
  <img src="docs/architecture.svg" alt="Cuecard Architecture — One Pure-Rack Engine, Two Modes" width="100%">
</p>

## Provider Matrix

Verified end-to-end against real upstream gems (`anthropic 2.25.0`, `openai 1.21.1`, `ruby_llm 2.3.0`) and `Rack::Lint`:

| Provider | Endpoints | Structured Output | Tool Use | Streaming | Fault Envelopes |
| --- | --- | --- | --- | --- | --- |
| **Anthropic** | `POST /v1/messages`, `/count_tokens`, `GET /v1/models` | `output_config.format.schema` (+ legacy `output_format`) | `tools` → `tool_use` | `event:` SSE → `message_stop` | `529 overloaded_error` / `429 rate_limit_error` |
| **OpenAI Responses** | `POST /v1/responses`, `/input_tokens`, `GET /v1/models` | `text.format.schema` | flat `tools` → `function_call` | `event:` SSE + `sequence_number` | `503 server_error` / `429 rate_limit_error` (`rate_limit_exceeded`) |
| **OpenAI Chat** | `POST /v1/chat/completions`, `/embeddings`, `GET /v1/models` | `response_format.json_schema.schema` | nested `tools[].function` | `data:` SSE + `[DONE]` | `503 server_error` / `429 rate_limit_error` (`rate_limit_exceeded`) |
| **Google Gemini** | `POST /v1beta/models/:model:generateContent`<br>`:streamGenerateContent`, `:embedContent`, `:batchEmbedContents`, `:countTokens`, `GET /v1beta/models` | `responseJsonSchema` & OpenAPI `responseSchema` | `functionDeclarations` → `functionCall` | `?alt=sse` or JSON array | `503 UNAVAILABLE` / `429 RESOURCE_EXHAUSTED` + `RetryInfo` |
| **OpenAI-Compatible** | Configurable prefix | Same as OpenAI | Same as OpenAI | Same as OpenAI | Ollama, Groq, Together, DeepSeek, vLLM, OpenRouter |

See [`docs/PROVIDER_MATRIX.md`](docs/PROVIDER_MATRIX.md) for exact payload shapes and SSE sequences.

---

## Custom Cue Card Responders

When a JSON Schema alone can't express a business rule, register a **Cue Card** matcher (LIFO precedence; use bare `on_*` in `config/cuecard.rb`, or prefix with `cuecard.` inside Minitest/RSpec tests):

```ruby
cuecard.on_schema(properties: %w[label summary], name: "Ticket") { |req| { label: "bug", summary: "Model: #{req.model}" } }
cuecard.on_tool("lookup_order") { Cuecard.tool_call("lookup_order", order_id: "ORD-1001") }
cuecard.on_prompt(/refund/i, once: true) { "Refund queued." }
cuecard.on_model(/haiku/) { "Fast deterministic answer." }
cuecard.on_provider(:gemini) { "Hello from Gemini Cuecard." }
```

## Real-API Safety Guard

`Cuecard.block_real_calls!` (enabled automatically by `Cuecard::Minitest`, `Cuecard::RSpec`, and the optional Rails Railtie in `test` env) raises `Cuecard::RealCallBlockedError` on accidental outbound calls to real provider APIs. Opt in explicitly when running live smoke checks:

```bash
REAL_LLM=1 bundle exec rake test           # allow all providers
REAL_ANTHROPIC=1 bundle exec rake test     # allow Anthropic only
```

## Measured Performance

Run `bundle exec ruby scripts/benchmark.rb` locally (1,000 full WebMock `.to_rack` Anthropic structured-output calls with nested arrays & formats):

```text
Cuecard in-process benchmark (1000 WebMock .to_rack calls):
  Total time:   0.268s
  Latency/call: 0.268 ms
  Throughput:   3735 calls/s
  API spend:    $0.00
```

## AI Coding-Agent Skill

Cuecard bundles [`skills/cuecard/SKILL.md`](skills/cuecard/SKILL.md) so coding agents know how to test AI features against Cuecard in-process or via `exe/cuecard` with zero token spend.

---

## Documentation & Community

- **[Interactive Guide Hub](https://quintinadam.github.io/cuecard/guide/)** — Standalone retro-modern docs site (`docs/guide/index.html`)
- **[Wiki](docs/wiki/Home.md)** — Minitest, RSpec, `RubyLLM`, Providers, Custom Cue Cards, Live Faults & Worktrees, Custom Providers
- **[Architecture RFC](docs/ARCHITECTURE.md)** & **[Brand Guide](docs/BRAND_GUIDE.md)**
- **[Roadmap & Good First Issues](docs/ROADMAP.md)**
- **[Contributing](CONTRIBUTING.md)** · **[Code of Conduct](CODE_OF_CONDUCT.md)** · **[Security Policy](SECURITY.md)** · **[Changelog](CHANGELOG.md)**

## License

Released under the [MIT License](LICENSE). Copyright (c) 2027 Quintin Adam.
