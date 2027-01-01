# Cuecard Architecture RFC

> **Status:** Phase 0 RFC (awaiting approval before Phase 1 implementation)
> **Gem:** `cuecard` (RubyGems & GitHub `QuintinAdam/cuecard` verified available)
> **Runtime Requirement:** Ruby `>= 3.2`, `rack >= 2.2, < 4.0` (zero Rails dependency in core)

## 1. Vision & Design Principles

Teams building AI features in Ruby and Rails currently face two bad options: burn real API tokens (and leak sensitive payloads) during development and CI, or maintain brittle, hand-written HTTP stubs that rot every time a JSON Schema or tool definition changes.

**Cuecard** solves both with **one tiny, pure-Rack engine**:

1. **Zero-Rails Core:** `rack` is the sole runtime dependency. No ActiveSupport, no Railtie loaded unless Rails is explicitly present, no mandatory web server gem.
2. **One Engine, Two Modes:**
   - **In-Process Test Mode (Minitest & RSpec):** Mounts directly into WebMock via `.to_rack` — zero ports, zero background processes, ~0.1 ms/call, deterministic `seed:`.
   - **Local HTTP Server Mode (Dev, System Tests, Parallel Worktrees, CI):** Serves the exact same `Cuecard::App` via `exe/cuecard` with configurable latency, live SSE streaming, one-line stderr request logging, and instant filesystem fault-injection flags usable by Rails, Sidekiq, Playwright/Capybara, or non-Ruby clients (`curl`, Node, Python).
3. **Schema-Aware by Default, Programmable When Needed:** Incoming JSON Schemas and tool schemas are synthesized on the fly into valid, deterministic JSON. When a schema cannot express a business invariant (e.g., uniqueness across prior turns, domain-specific IDs, error edge cases), users register clean Ruby matchers called **Cue Cards**.
4. **Authentic Wire Contracts:** Every provider adapter speaks the real provider's request, response, streaming SSE, header, and error envelope contracts verified against `anthropic` v2.25.0, `openai` v1.21.1, `ruby-openai` v8.3.0, `ruby_llm` v2.3.0, and the Google Gemini v1beta REST API.
5. **100% Clean-Room & Safe by Default:** Zero proprietary fixtures or domain logic. Real-API safety guard blocks accidental outbound calls to Anthropic, OpenAI, and Google Gemini hosts in tests unless explicitly opted in via environment variable.

## 2. System Overview

```mermaid
flowchart LR
  subgraph Tests["In-Process Tests (~0.1 ms, zero ports)"]
    MT["Minitest (Cuecard::Minitest)"]
    RS["RSpec (Cuecard::RSpec)"]
    WM["WebMock .to_rack"]
    MT --> WM
    RS --> WM
  end

  subgraph Dev["Local Dev / System Tests / Worktrees"]
    Rails["Rails / Sidekiq / RubyLLM"]
    Ext["Playwright / curl / Node / Python"]
    CLI["exe/cuecard (Puma / WEBrick / Simple HTTP)"]
    Rails --> CLI
    Ext --> CLI
  end

  subgraph Core["Cuecard::App (Pure Rack 2 & 3)"]
    Router["Provider Router"]
    Rec["Recorder (Monitor-guarded)"]
    Faults["FaultInjector (Queue + Flag Files)"]
    DSL["ResponderRegistry (Cue Cards, LIFO)"]
    Synth["SchemaSynthesizer (Seeded RNG)"]
    Fmt["Provider Formatter (JSON / SSE / Error)"]
    Router --> Rec --> Faults --> DSL --> Synth --> Fmt
  end

  WM --> Router
  CLI --> Router

  subgraph Meta["Introspection & Safety"]
    Health["GET /health"]
    Inspect["GET / DELETE /_cuecard/requests"]
    Guard["Cuecard::Guard (Block Real LLM Hosts)"]
  end

  Router -.-> Health
  Router -.-> Inspect
```

## 3. Planned Directory & Module Layout

```text
cuecard/
├── exe/
│   └── cuecard                            # CLI server runner (--port, --delay, --state-dir, --config, --server)
├── lib/
│   ├── cuecard.rb                         # Public entrypoint, helpers (tool_call, error, configure, register_provider)
│   ├── cuecard/
│   │   ├── version.rb                     # Cuecard::VERSION
│   │   ├── configuration.rb               # Global & per-harness configuration
│   │   ├── app.rb                         # Pure-Rack application (Rack 2 & 3 compliant)
│   │   ├── request.rb                     # Canonical provider-agnostic request object
│   │   ├── response.rb                    # Canonical response / tool_call / error data objects
│   │   ├── recorder.rb                    # Thread-safe request history & query helpers
│   │   ├── schema_synthesizer.rb          # Deterministic JSON Schema + OpenAPI 3.03 synthesizer
│   │   ├── responder_registry.rb          # Cue Card matcher DSL (LIFO, once:, times:)
│   │   ├── fault_injector.rb              # In-memory fault queue + atomic filesystem flag files
│   │   ├── sse.rb                         # Shared SSE framing helper (strict trailing \n\n)
│   │   ├── guard.rb                       # Real-API host blocker (REAL_LLM / REAL_ANTHROPIC / etc.)
│   │   ├── harness.rb                     # Shared test harness backing Minitest & RSpec
│   │   ├── minitest.rb                    # Cuecard::Minitest module & assertions
│   │   ├── rspec.rb                       # Cuecard::RSpec module & idiomatic matchers
│   │   ├── railtie.rb                     # Optional Rails Railtie (loaded only when Rails is defined)
│   │   ├── providers/
│   │   │   ├── base.rb                    # Provider interface & shared helpers
│   │   │   ├── anthropic.rb               # POST /v1/messages (text, schema, tools, SSE, errors)
│   │   │   ├── openai.rb                  # POST /v1/responses & /v1/chat/completions
│   │   │   ├── openai_compatible.rb       # Reusable adapter for Ollama, Groq, Together, DeepSeek, etc.
│   │   │   └── gemini.rb                  # POST /v1beta/models/:model:generateContent & :streamGenerateContent
│   │   ├── integrations/
│   │   │   └── ruby_llm.rb                # Cuecard.configure_ruby_llm! (in-process & HTTP modes)
│   │   └── server/
│   │       ├── runner.rb                  # Server selection (--server auto|puma|webrick|simple)
│   │       └── simple.rb                  # Zero-gem stdlib TCPServer HTTP/1.1 fallback (streaming-capable)
│   └── generators/
│       └── cuecard/install/               # `rails g cuecard:install` generator + templates
├── templates/
│   ├── Procfile.dev.tt                    # Sample Procfile.dev entry for Cuecard
│   ├── cuecard.rb.tt                      # Starter config/cuecard.rb with Cue Card examples
│   └── worktree.env.example               # Parallel git worktree port configuration
├── skills/
│   └── cuecard/SKILL.md                   # Coding-agent skill for zero-token local AI testing
├── docs/
│   ├── ARCHITECTURE.md
│   ├── PROVIDER_MATRIX.md
│   ├── BRAND_GUIDE.md
│   └── PLAN.md
├── spec/                                  # RSpec suite (matchers, providers, RubyLLM, CLI)
└── test/                                  # Minitest suite (core, synthesizer, faults, SDK contracts)
```

## 4. Core Component Specifications

### 4.1 `Cuecard::App` (Pure Rack 2 & 3)
- Implements standard `#call(env)` returning `[status, headers, body]` with **all-lowercase header keys** for full Rack 2.2 and Rack 3.x compatibility.
- Built-in control/introspection routes:
  - `GET /health` → `200 application/json` `{ "status": "ok", "version": "...", "providers": [...] }`
  - `GET /_cuecard/requests` → `200 application/json` recorded canonical requests (great for Playwright/system-test assertions from outside Ruby)
  - `DELETE /_cuecard/requests` → `204` clears recorded requests
- Provider dispatch delegates to registered `Cuecard::Providers::Base` instances via `provider.match?(method, path)`.
- Emits one-line stderr request logs (configurable via `log:` IO or `nil` to silence in tests):
  ```text
  [cuecard] anthropic/claude-sonnet-4-6 keys=label,summary images=1 200 1ms
  [cuecard] openai/gpt-4o stream=true tools=get_weather 200 12ms
  [cuecard] gemini/gemini-2.5-flash fault=busy 503 0ms
  ```
- Thread-safety: internal state (`Recorder`, `ResponderRegistry`, in-memory `FaultInjector` queue) is protected by `Monitor`; cross-process flag files use `File#flock(File::LOCK_EX)`.
- Latency control: reads live `delay` flag file if `state_dir` is set, otherwise uses configured `delay:` (`0` in tests by default). Uses streaming chunk delay slicing when `stream: true`.

### 4.2 `Cuecard::Request` & `Cuecard::Response`
Canonical provider-agnostic value objects passed to Cue Card responders and stored in `Recorder`:

- **`Cuecard::Request`:**
  - `provider` (`:anthropic`, `:openai`, `:gemini`, or custom Symbol)
  - `endpoint` (`:messages`, `:responses`, `:chat_completions`, `:generate_content`, etc.)
  - `model` (`String`)
  - `system` (`String` or `nil`)
  - `messages` (`Array<Hash>` normalized `{ role:, content:, tool_calls:, tool_results: }`)
  - `prompt_text` (`String` — concatenated user text for regex matching)
  - `schema` (`Hash` or `nil` — extracted structured output JSON Schema)
  - `schema_name` (`String` or `nil`)
  - `tools` (`Array<Hash>` — normalized `{ name:, description:, input_schema: }`)
  - `tool_choice` (`Hash` — normalized `{ mode: :auto | :any | :none | :tool, name: nil }`)
  - `stream?` (`Boolean`)
  - `images_count`, `documents_count` (`Integer`)
  - `raw_body` (`Hash`), `headers` (`Hash`), `path` (`String`), `query` (`Hash`)
  - `has_tool_results?` (`Boolean` — true when conversation already contains a tool output, preventing infinite loops in multi-turn agent loops)
- **`Cuecard::Response`:**
  - Constructors on `Cuecard`:
    - `Cuecard.text("...")`
    - `Cuecard.json({ ... })`
    - `Cuecard.tool_call("lookup_order", { order_id: "123" })` (supports array of tool calls)
    - `Cuecard.error(status, message, type: nil, code: nil, retry_after: nil)`
  - Plain return values from Cue Card blocks are auto-coerced: `Hash`/`Array` → JSON response, `String` → text (or JSON text when request expects schema), `Cuecard::Response` → used directly.

### 4.3 `Cuecard::SchemaSynthesizer`
Pure-Ruby deterministic JSON Schema synthesizer:
- Uses an isolated `Random.new(seed)` instance per synthesis call (never mutates global `Kernel.rand` / `Kernel.srand`).
- **Supported keywords:**
  - `type` (string, array of types for nullable union e.g. `["string", "null"]`, plus **uppercase OpenAPI 3.03** types from Gemini legacy `responseSchema`: `OBJECT`, `ARRAY`, `STRING`, `INTEGER`, `NUMBER`, `BOOLEAN`)
  - `nullable: true`
  - `properties`, `required`, `additionalProperties`
  - `items`, `prefixItems`, `minItems`, `maxItems`, `uniqueItems`
  - `const`, `enum`
  - `$ref` resolution against `#/$defs/...`, `#/definitions/...`, and arbitrary JSON Pointer paths with **cycle detection** (prevents `SystemStackError` on recursive schemas)
  - `anyOf`, `oneOf`, `allOf` (merges object properties for `allOf`; chooses deterministic non-null branch for `anyOf`/`oneOf`)
  - Numeric constraints: `minimum`, `maximum`, `exclusiveMinimum`, `exclusiveMaximum`, `multipleOf`
  - String constraints: `minLength`, `maxLength`
  - `format`: `email`, `uri`, `url`, `date`, `date-time`, `uuid`, `ipv4`, `hostname`
  - `default` and `examples` (used deterministically when valid and present if `prefer_examples: true`, otherwise deterministic values respecting constraints)

### 4.4 `Cuecard::ResponderRegistry` ("Cue Cards" DSL)
Registers custom responders with identical syntax in Minitest, RSpec, and `config/cuecard.rb`:

- **Precedence:** **LIFO** (most recently registered matcher wins, so test-local Cue Cards cleanly override global defaults loaded from `config/cuecard.rb`).
- **Lifetime options:** `once: true` or `times: n` (auto-expires after matching `n` requests).
- **Matchers:**
  - `on_schema(properties: [...], name: nil, ...) { |req| ... }`
  - `on_tool("lookup_order", after_result: false, ...) { |req| ... }`
  - `on_prompt(/refund/i, ...) { |req| ... }`
  - `on_model(/haiku/, ...) { |req| ... }`
  - `on_provider(:anthropic, ...) { |req| ... }`
  - `on(provider: nil, model: nil, prompt: nil, tool: nil, schema: nil, ...) { |req| ... }` (combinable conditions)
  - `on_request(predicate) { |req| ... }`
- **Tool Auto-Call Policy:** To prevent apps that attach default tools to every chat from getting stuck in infinite tool-call loops, Cuecard emits synthesized `tool_use` / `function_call` / `functionCall` payloads only when:
  1. `tool_choice` forces a tool (`any`, `required`, or named `tool`), **or**
  2. A registered `on_tool` Cue Card matches (and `!req.has_tool_results?` unless `after_result: true`), **or**
  3. `auto_call_tools: true` is explicitly configured.
  Otherwise, `tool_choice: :auto` returns a text or structured JSON response.

### 4.5 `Cuecard::FaultInjector`
Supports both in-memory programmatic faults (tests) and live filesystem flag files (dev/QA/browser tests without restarting the server).

- **Precedence Order (highest to lowest):**
  1. In-memory fault queue (FIFO): `overload_next!(n = 1)`, `rate_limit_next!(n = 1, retry_after: 2)`, `fail_next!(status = 400, message = "...", type: nil, count: 1)`
  2. `tmp/cuecard/fail` — while present, returns HTTP `400` (`invalid_request_error` / `INVALID_ARGUMENT`) with message from file contents (or sensible default) until deleted.
  3. `tmp/cuecard/busy` — integer countdown (protected by `File::LOCK_EX`); next N calls return provider-authentic overload (`529 overloaded_error` for Anthropic, `503 service_unavailable_error` for OpenAI, `503 UNAVAILABLE` for Gemini); auto-decrements and deletes file at `0`.
  4. `tmp/cuecard/rate_limit` — integer countdown (or `count:retry_after`, default `retry_after: 2`); returns HTTP `429` with `Retry-After` header (and `google.rpc.RetryInfo` on Gemini); auto-decrements and deletes file at `0`.
  5. `tmp/cuecard/delay` — numeric seconds read live on each request (overrides server `--delay` without restart).
  6. Matched Cue Card responder.
  7. `SchemaSynthesizer` / default text response.

### 4.6 `Cuecard::Guard` (Real-API Safety Guard)
- Enabled via `Cuecard.block_real_calls!` (enabled automatically by `Cuecard::Minitest`, `Cuecard::RSpec`, and opt-in `Cuecard::Railtie` in `test` env).
- Intercepts outbound requests targeting:
  - `api.anthropic.com` (bypass: `REAL_LLM=1` or `REAL_ANTHROPIC=1`)
  - `api.openai.com` (bypass: `REAL_LLM=1` or `REAL_OPENAI=1`)
  - `generativelanguage.googleapis.com` (bypass: `REAL_LLM=1` or `REAL_GEMINI=1`)
- Raises `Cuecard::RealCallBlockedError` with an actionable message showing how to stub with Cuecard or opt in with the exact env var.

### 4.7 Integrations & CLI Server
- **`Cuecard::Minitest` & `Cuecard::RSpec`:** Delegate to shared `Cuecard::Harness` to mount WebMock `.to_rack` stubs for Anthropic, OpenAI, and Gemini base URLs (default `delay: 0`), reset recorder/faults/test-local responders between examples, expose helpers, and provide idiomatic assertions/matchers.
- **`Cuecard::Integrations::RubyLLM`:** `Cuecard.configure_ruby_llm!(mode: :test | :dev, port: 4700, context: false, max_retries: nil)` configures `RubyLLM` (or returns an isolated `RubyLLM.context`) pointing `anthropic_api_base`, `openai_api_base`, and `gemini_api_base` at Cuecard with non-blank dummy keys and `model_registry_file = nil` in test mode.
- **`Cuecard::Railtie` & `rails g cuecard:install`:** Optional Rails integration; generates `config/cuecard.rb`, initializer hook, and sample `Procfile.dev` entry.
- **`exe/cuecard` CLI & `Cuecard::Server::Runner`:**
  - Flags: `--port` (default reads `ENV["CUECARD_PORT"] || ENV["FAKE_LLM_PORT"] || "4700"`), `--host` (`127.0.0.1`), `--delay` (`0.0` or env `CUECARD_DELAY`/`DELAY`), `--state-dir` (`tmp/cuecard`), `--config` (`config/cuecard.rb`), `--seed`, `--server` (`auto|puma|webrick|simple`), `--quiet`, `--version`, `--help`.
  - `--server auto` prefers Puma (if installed) → WEBrick (if installed) → built-in zero-gem stdlib HTTP/1.1 `Cuecard::Server::Simple` (supports chunked SSE streaming), ensuring `cuecard` runs out of the box even with no extra server gems.

## 5. Public API Preview

### Minitest
```ruby
class SummaryServiceTest < Minitest::Test
  include Cuecard::Minitest

  def test_generates_structured_summary
    cuecard.on_prompt(/urgent/i) do
      { priority: "high", summary: "Escalated ticket" }
    end

    result = SummaryService.call("Urgent: checkout failed")

    assert_equal "high", result.priority
    assert_llm_called times: 1, provider: :anthropic, model: /sonnet/
  end

  def test_retries_on_overload
    cuecard.overload_next!(1)
    assert_equal "ok", SummaryService.call("hi").status
    assert_llm_called times: 2
  end
end
```

### RSpec
```ruby
RSpec.describe SummaryService do
  include Cuecard::RSpec

  it "calls lookup_order tool and handles rate limits" do
    cuecard.rate_limit_next!(retry_after: 1)
    cuecard.on_tool("lookup_order") { Cuecard.tool_call("lookup_order", order_id: "ORD-42") }

    described_class.call("Where is order ORD-42?")

    expect(cuecard).to have_received_llm_request.times(2).with_model(/sonnet/)
    expect(cuecard).to have_called_llm_tool("lookup_order")
  end
end
```

### `RubyLLM` Integration
```ruby
# Test mode (in-process WebMock, zero ports, model_registry_file: nil, max_retries: 0)
Cuecard.configure_ruby_llm!

# Dev mode (pointing at running `bundle exec cuecard --port 4700`)
Cuecard.configure_ruby_llm!(url: "http://127.0.0.1:4700")

# Isolated context (multi-tenant or parallel tests without mutating global RubyLLM.config)
ctx = Cuecard.ruby_llm_context
chat = ctx.chat(model: "claude-sonnet-4-6", provider: :anthropic, assume_model_exists: true)
chat.with_schema(SummarySchema).ask("Summarize this order")
```

### Dev CLI & Live Fault Flags
```bash
# Start local Cuecard server (works with Rails, Sidekiq, Playwright, curl, Node, Python)
bundle exec cuecard --port 4700 --delay 1.5 --state-dir tmp/cuecard --config config/cuecard.rb

# Live fault injection — no restart required:
touch tmp/cuecard/fail                 # HTTP 400 until removed
echo 2 > tmp/cuecard/busy              # Next 2 calls return 529/503, then auto-deletes
echo 1 > tmp/cuecard/rate_limit        # Next call returns 429 with Retry-After, then auto-deletes
echo 8 > tmp/cuecard/delay             # Live-adjusts latency to 8 seconds
```

## 6. Performance & Security Targets

- **In-Process Latency:** ~0.1–0.2 ms per call (target verified by benchmark in Phase 2A).
- **Zero External Network in Tests:** Verified by `Cuecard::Guard` and WebMock.
- **No Unbounded Memory Growth:** `Recorder` supports optional `max_requests:` ring cap for long-running dev servers (default uncapped in tests, capped at 500 in CLI server mode).
- **No Code Execution from Untrusted Input:** Flag files are parsed strictly as integers/floats/plain text; `config/cuecard.rb` is loaded strictly from explicit local path.
