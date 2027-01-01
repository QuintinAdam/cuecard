# Welcome to the Cuecard Wiki

**Cuecard** is a schema-aware, zero-Rails local mock LLM server and testing harness for Ruby and Rails. One pure-Rack engine (`rack >= 2.2, < 4.0`) powers both:

- **In-process tests** via WebMock `.to_rack` (`~0.27 ms/call`, zero ports, `$0.00` token spend)
- **Local HTTP dev servers** via `bundle exec cuecard` (realistic latency, live SSE streaming, atomic fault-injection flags)

## Quick Navigation

1. [Minitest Guide](Minitest-Guide.md) — Auto-mounting, assertions, fault injection, and real-call safety guard.
2. [RSpec Guide](RSpec-Guide.md) — Lifecycle hooks, fluent matchers, and example isolation.
3. [Using with RubyLLM](Using-with-RubyLLM.md) — One-line setup for `ruby_llm` 2.x across Anthropic, OpenAI Responses, OpenAI Chat Completions, and Gemini.
4. [Providers: Anthropic, OpenAI & Gemini](Providers-Anthropic-OpenAI-Gemini.md) — Verified wire contracts, streaming frames, and error envelopes.
5. [Custom Cue Card Responders](Custom-Cue-Card-Responders.md) — LIFO matchers, `once:` / `times:`, and multi-turn tool loops.
6. [Live Dev Fault Injection & Worktrees](Live-Dev-Fault-Injection-and-Worktrees.md) — `exe/cuecard`, `Procfile.dev`, parallel git worktrees, and live `fail`/`busy`/`rate_limit`/`delay` flags.
7. [Writing a Custom Provider](Writing-a-Custom-Provider.md) — Extending `Cuecard::Providers::OpenAICompatible` or `Cuecard::Providers::Base`.

## Installation

```ruby
# Gemfile
gem "cuecard", group: %i[development test]
```

Or in a Rails app:

```bash
bundle add cuecard --group development,test
bin/rails generate cuecard:install
```
