# Cuecard Execution Plan

## Phase 0 — Research, Naming & Architecture RFC *(Complete — Awaiting Sign-Off)*

- [x] Verify `cuecard` availability:
  - **RubyGems.org:** HTTP `404` (`cuecard` is available).
  - **GitHub:** `QuintinAdam/cuecard` is available (only unrelated older repo `joshuam/cuecards` exists in Ruby search).
- [x] Local toolchain check:
  - Rubies installed via `mise`: `3.3.4`, `3.3.6`, `3.3.11`, `3.4.8`, `3.4.12`, `3.4.13`, `4.0.1` (default).
  - Media tools: `ffmpeg` and `isocast` installed (`vhs` not installed; Phase 3B will use `isocast` / scripted terminal capture + `ffmpeg`).
- [x] Parallel research sessions completed:
  - Official `anthropic` gem (`2.25.0`) + Messages API + SSE + errors.
  - Official `openai` gem (`1.21.1`) + `ruby-openai` (`8.3.0`) + `/v1/responses` + `/v1/chat/completions` + SSE + errors.
  - `ruby_llm` gem (`2.3.0`) routing/Faraday/WebMock quirks + Google Gemini `v1beta` REST API + SSE + `RetryInfo`.
- [x] Initialize clean-room repository at `/Users/quintin/Code/cuecard` (`main` branch).
- [x] Author RFC docs: `ARCHITECTURE.md`, `PROVIDER_MATRIX.md`, `BRAND_GUIDE.md`, `PLAN.md`.
- [ ] **Approval Gate:** User sign-off on RFC & public API before starting Phase 1.

---

## Phase 1 — Parallel Build Sessions (Isolated Git Worktrees)

### Session 1A — Core Rack App, Schema Synthesizer, Fault Flags & Responder DSL
- Gem skeleton (`cuecard.gemspec`, `Gemfile`, `Rakefile`, `lib/cuecard.rb`, `lib/cuecard/version.rb`, `lib/cuecard/configuration.rb`).
- `Cuecard::Request`, `Cuecard::Response` (+ `Cuecard.text`, `.json`, `.tool_call`, `.error`).
- `Cuecard::SchemaSynthesizer` (seeded `Random.new(seed)`, JSON Schema + Gemini uppercase OpenAPI types, `$ref` cycle guard, `const`/`enum`/`anyOf`/`oneOf`/`allOf`/numeric/string/`format`).
- `Cuecard::ResponderRegistry` (LIFO, `once:`/`times:`, `on_schema`, `on_tool`, `on_prompt`, `on_model`, `on_provider`, `on`, `on_request`).
- `Cuecard::FaultInjector` (in-memory FIFO queue + atomic `File::LOCK_EX` flag files: `fail`, `busy`, `rate_limit`, `delay`).
- `Cuecard::SSE`, `Cuecard::Recorder` (`Monitor`-guarded), `Cuecard::App` (Rack 2 & 3 lowercase headers, `/health`, `/_cuecard/requests`, one-line stderr logger).
- Full Minitest unit suite.

### Session 1B — Provider Adapters (Anthropic, OpenAI, Gemini, OpenAI-Compatible)
- `Cuecard::Providers::Base` contract.
- `Cuecard::Providers::Anthropic` (`POST /v1/messages`, `output_config` + legacy `output_format`, `tools`/`tool_choice`, multimodal counts, full `event:` SSE for text + `input_json_delta`, error envelopes `400`/`401`/`429`/`500`/`529`).
- `Cuecard::Providers::OpenAI` (`POST /v1/responses` + `POST /v1/chat/completions`, structured outputs, function calls, exact SSE sequences incl. `response.created` first + `sequence_number` + `include_usage` + `[DONE]`, error envelopes `400`/`401`/`429`/`500`/`503`).
- `Cuecard::Providers::OpenAICompatible` reusable base.
- `Cuecard::Providers::Gemini` (`:generateContent` + `:streamGenerateContent`, `?alt=sse` + JSON array fallback, `responseJsonSchema` + `responseSchema`, `functionDeclarations` → `functionCall`, `google.rpc.Status` + `RetryInfo`).
- Fixture-verified payload contract tests for every provider (text, structured output, tool call, streaming text, streaming tool call, errors).

### Session 1C — Minitest, RSpec, `RubyLLM`, Guard & Rails Railtie
- `Cuecard::Guard` (`block_real_calls!`, `REAL_LLM=1`, `REAL_ANTHROPIC=1`, `REAL_OPENAI=1`, `REAL_GEMINI=1`).
- `Cuecard::Harness` shared WebMock lifecycle manager.
- `Cuecard::Minitest` (`cuecard`, `assert_llm_called`, `assert_llm_not_called`, `assert_llm_tool_called`).
- `Cuecard::RSpec` (`cuecard`, `have_received_llm_request`, `have_called_llm_tool`).
- `Cuecard::Integrations::RubyLLM` (`configure_ruby_llm!`, `ruby_llm_context`).
- `Cuecard::Railtie` (opt-in) + `rails g cuecard:install`.
- Real SDK integration tests against `anthropic`, `openai`, `ruby-openai`, and `ruby_llm` gems.

### Session 1D — Dev CLI, Live Controls, Starter Configs & Agent Skill
- `exe/cuecard` CLI with `--port`, `--host`, `--delay`, `--state-dir`, `--config`, `--seed`, `--server`, `--quiet`, `--version`, `--help`.
- `Cuecard::Server::Runner` (`auto` → Puma → WEBrick → built-in stdlib `Cuecard::Server::Simple` with chunked SSE streaming).
- `templates/` (`Procfile.dev.tt`, `cuecard.rb.tt`, `worktree.env.example`).
- `skills/cuecard/SKILL.md` for coding agents to test AI features with zero token spend.
- CLI smoke tests (startup, `/health`, streaming SSE, `busy`/`fail`/`rate_limit`/`delay` flag files, graceful SIGINT).

---

## Phase 2 — Independent Enhance & Verify Sessions

### Session 2A — DX Polish, Thread-Safety & Benchmarks
- Crisp error messages for misconfigured base URLs, unknown flags, invalid JSON schemas, or missing WebMock.
- Parallel thread-safety stress tests (concurrent requests across Minitest/RSpec threads + concurrent `busy` file decrements).
- Benchmark script verifying in-process latency target (~0.1–0.2 ms/call).

### Session 2B — Independent Verification & Clean-Room Audit
- Run full Minitest, RSpec, CLI, streaming, fault-flag, and RuboCop suites across local Rubies (`3.3`, `3.4`, `4.0.1`).
- Dogfood test in a fresh dummy Rails 8 app: `bundle add cuecard` → `rails g cuecard:install` → Minitest + RSpec + `RubyLLM` + official `anthropic` gem + foreground `cuecard` server with live `busy`/`fail` flag files.
- Full clean-room audit across files and git history.

---

## Phase 3 — Brand Art, Demo Video, Wiki & Open-Source Launch Kit

### Session 3A — Brand Art & Visual Assets
- Retro-modern **Cuecard** logo, `docs/hero-banner.png`, `docs/og-card.png`, `docs/architecture.svg`, crisp terminal screenshots following `docs/BRAND_GUIDE.md`.

### Session 3B — 30-Second Launch Video & Preview GIF
- Capture `docs/promo/cuecard-demo.mp4` and `docs/promo/cuecard-preview.gif` (`isocast` / terminal recorder + `ffmpeg`) showing:
  1. Minitest + RSpec suite passing against Claude + `RubyLLM` structured outputs in `<0.5s` with `$0.00` spend.
  2. `echo 2 > tmp/cuecard/busy` live in dev and retries recovering cleanly.
  3. Live SSE streaming in the terminal.

### Session 3C — ChiRen-Grade Docs, Wiki, Governance & CI
- `README.md`, `docs/wiki/` (8 pages + `_Sidebar.md`) + `wiki-sync.yml`.
- `docs/guide/index.html` + `pages.yml`.
- `docs/ROADMAP.md`, `LICENSE` (MIT), `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`, `SECURITY.md`, `CHANGELOG.md`, `CITATION.cff`.
- `.github/` (`CODEOWNERS`, `dependabot.yml`, `PULL_REQUEST_TEMPLATE.md`, YAML `ISSUE_TEMPLATE/`s).
- `.github/workflows/` (`ci.yml` across Ruby 3.2/3.3/3.4, `codeql.yml`, `scorecard.yml`, `links.yml`, `release.yml`).

---

## Final Ship Criteria

1. All Minitest, RSpec, CLI, streaming, fault-flag, and RuboCop suites pass cleanly across Ruby 3.2–3.4.
2. Fresh dummy Rails app dogfood test verifies `bundle add cuecard` → `rails g cuecard:install` → Minitest + RSpec + `RubyLLM` + foreground `cuecard` dev server with live `busy`/`fail` flags.
3. Zero private/legacy domain leakage anywhere in files or git history.
4. Hero art, promo video + preview GIF, wiki, CI/Scorecard workflows, and templates all verified and rendering cleanly.
