# Cuecard Roadmap

Cuecard stays intentionally small, zero-Rails in core, and faithful to real provider wire contracts. Below are the planned milestones and scoped **Good First Issues**.

## v0.1.x — Foundation *(Current)*

- Pure-Rack engine (`rack >= 2.2, < 4.0`) compatible with Rack 2 & Rack 3.
- Deterministic JSON Schema + OpenAPI 3.03 synthesizer.
- Cue Card matcher DSL (`on_schema`, `on_tool`, `on_prompt`, `on_model`, `on_provider`, `on`, `on_request`).
- Anthropic Messages, OpenAI Responses & Chat Completions, OpenAI-Compatible, and Google Gemini adapters.
- First-class `Cuecard::Minitest`, `Cuecard::RSpec`, `Cuecard::Integrations::RubyLLM`, `Cuecard::Guard`, optional `Cuecard::Railtie`, and `rails g cuecard:install`.
- Local dev server CLI (`exe/cuecard`) with Puma / WEBrick / zero-gem stdlib HTTP/1.1 + live fault-injection flags.

## v0.2.x — Ecosystem & Hybrid Workflows

- **AWS Bedrock Adapter** *(Good First Issue)* — Support Anthropic/Converse payloads under `/model/:id/invoke` and `/converse`.
- **Google Vertex AI Adapter** *(Good First Issue)* — Support project/region-scoped Gemini endpoints.
- **VCR / Cassette Hybrid Mode** — Record real LLM responses once (`CUECARD_RECORD=1`) and replay them deterministically while still falling back to schema synthesis for new schemas.
- **Lightweight Web Request Inspector (`/_cuecard`)** — Optional built-in HTML page rendered by `exe/cuecard` for inspecting recorded requests, headers, schemas, and toggling `fail`/`busy`/`rate_limit`/`delay` from the browser.

## v0.3.x — Developer Ergonomics

- **Langchainrb & DSPy.rb Guides / Helpers** *(Good First Issue)* — Cookbook examples and contract tests.
- **Parallel Test Worker Helpers** — Built-in recipes for Minitest parallel workers and `parallel_tests` with per-worker state dirs.
- **Latency Jitter & Partial-Stream Faults** — Mid-stream `event: error` injection for testing resilient SSE consumers.
- **JSON Schema `pattern` Synthesis** — Lightweight generator for simple regex patterns (SKUs, postal codes, ISO codes).

Want to pick up a Good First Issue? Open an issue or check [`CONTRIBUTING.md`](../CONTRIBUTING.md) to get started.
