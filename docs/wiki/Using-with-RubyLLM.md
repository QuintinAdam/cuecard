# Using with RubyLLM

Cuecard ships first-class support for **`ruby_llm` 2.x** across Anthropic, OpenAI (both Responses and Chat Completions protocols), and Google Gemini.

## One-Line Global Setup

```ruby
# Test mode (in-process WebMock, zero ports)
Cuecard.configure_ruby_llm!

# Dev mode (pointing at running `bundle exec cuecard --port 4700`)
Cuecard.configure_ruby_llm!(url: "http://127.0.0.1:4700")
```

## Isolated Contexts (Recommended for Parallel Tests)

```ruby
ctx = Cuecard.ruby_llm_context
chat = ctx.chat(model: "claude-sonnet-4-6", provider: :anthropic, assume_model_exists: true)

# Structured output
msg = chat.with_schema(SummarySchema).ask("Summarize this ticket")
msg.parsed # => { "summary" => "alpha", "score" => 4 }

# Streaming
chat.ask("Write a short update") { |chunk| print chunk.content }

# OpenAI Chat Completions instead of RubyLLM 2.x default Responses API
chat_ctx = Cuecard.ruby_llm_context(openai_protocol: :chat_completions)
```

## Quirks Cuecard Handles Automatically

1. **Exact base URL suffixes:** `anthropic_api_base` (`http://host:port`), `openai_api_base` (`http://host:port/v1`), `gemini_api_base` (`http://host:port/v1beta`) — zero `ConfigurationError`s.
2. **Non-blank dummy keys:** `ruby_llm` normalizes `""` to `nil` and fails `ensure_configured!`; Cuecard sets `"cuecard-test-key"`.
3. **Strict `Content-Type` headers:** Non-streaming uses `application/json`; SSE streaming uses `text/event-stream` so Faraday's `JsonResponse` never crashes on SSE chunks.
4. **Strict SSE framing:** Every frame ends with `\n\n` and every provider emits its exact terminal event (`message_stop`, `response.completed`, `data: [DONE]`, or `finishReason: "STOP"`).
5. **Fast error tests:** Defaults `max_retries: 0` and `model_registry_file: nil` so tests never touch `~/.cache/ruby_llm/models.json` or hang in backoff loops.
