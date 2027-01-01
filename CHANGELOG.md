# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.1.0] - 2027-01-02

### Added

- **Pure-Rack Core (`Cuecard::App`):** Zero-Rails engine (`rack >= 2.2, < 4.0` sole runtime dependency) compatible with Rack 2.2 and Rack 3.x, thread-safe `Monitor`-guarded recorder, `GET /health`, `GET / DELETE /_cuecard/requests`, and concise one-line stderr request logging.
- **Deterministic JSON Schema Synthesizer (`Cuecard::SchemaSynthesizer`):** Supports `type`, nullable unions, `$ref`/`$defs`/`definitions` with cycle protection, `const`, `enum`, `anyOf`/`oneOf`/`allOf`, `minItems`/`maxItems`/`uniqueItems`, `minimum`/`maximum`/`exclusiveMinimum`/`exclusiveMaximum`/`multipleOf`, `minLength`/`maxLength`, `format` (`email`, `uri`, `url`, `date`, `date-time`, `uuid`, `ipv4`, `hostname`), Gemini uppercase OpenAPI 3.03 types, and isolated seeded `Random.new(seed)`.
- **Cue Card Responder DSL (`Cuecard::ResponderRegistry`):** LIFO matching with `once:` and `times:` support for `on_schema`, `on_tool` (with `after_result:`), `on_prompt`, `on_model`, `on_provider`, `on`, and `on_request`.
- **Fault Injection (`Cuecard::FaultInjector`):** Programmatic FIFO queue (`overload_next!`, `rate_limit_next!`, `fail_next!`) and live atomic filesystem flag files (`fail`, `busy`, `rate_limit`, `delay`) guarded by both `Monitor` and `File::LOCK_EX` with inode verification.
- **Multi-Provider Adapters:**
  - `Cuecard::Providers::Anthropic` (`POST /v1/messages`, `output_config` + legacy `output_format`, tools, multimodal counts, `event:` SSE streaming, `529 overloaded_error` / `429 rate_limit_error`).
  - `Cuecard::Providers::OpenAI` (`POST /v1/responses` and `POST /v1/chat/completions`, structured outputs, function calling, exact SSE sequences with `response.created` + `sequence_number` and `include_usage` + `[DONE]`, `503 service_unavailable_error` / `429 rate_limit_exceeded`).
  - `Cuecard::Providers::OpenAICompatible` reusable base for custom/local gateways (Ollama, Groq, Together, DeepSeek, vLLM, OpenRouter).
  - `Cuecard::Providers::Gemini` (`:generateContent` & `:streamGenerateContent`, `?alt=sse` and JSON array fallback, `responseJsonSchema` + uppercase `responseSchema`, `functionDeclarations` → `functionCall`, `google.rpc.Status` + `RetryInfo`).
- **First-Class Framework & SDK Integrations:**
  - `Cuecard::Minitest` (`cuecard`, `assert_llm_called`, `assert_llm_not_called`, `assert_llm_tool_called`).
  - `Cuecard::RSpec` (`cuecard`, `have_received_llm_request`, `have_called_llm_tool`).
  - `Cuecard::Integrations::RubyLLM` (`Cuecard.configure_ruby_llm!`, `Cuecard.ruby_llm_context`).
  - `Cuecard::Guard` (`REAL_LLM=1`, `REAL_ANTHROPIC=1`, `REAL_OPENAI=1`, `REAL_GEMINI=1`).
  - Optional `Cuecard::Railtie` and `rails g cuecard:install` generator.
- **Dev CLI Server (`exe/cuecard`):** Auto-selects Puma → WEBrick → built-in zero-gem stdlib HTTP/1.1 `Cuecard::Server::Simple` (chunked SSE streaming), live flag controls, `Procfile.dev` and parallel worktree templates.
- **AI Coding-Agent Skill:** Bundled `skills/cuecard/SKILL.md`.
- **Open-Source Launch Kit:** Brand art, architecture diagram, launch video & preview GIF, 8-page wiki, standalone interactive guide hub, governance templates, and CI/CodeQL/Scorecard/Link/Pages/Wiki/Release workflows.
