# Minitest Guide

Include `Cuecard::Minitest` in any Minitest or `ActiveSupport::TestCase` class to mount Cuecard in-process via WebMock (`delay: 0`, zero ports, automatic reset between tests).

## Basic Setup

```ruby
require "cuecard/minitest"
require "anthropic"

class TicketTriageTest < Minitest::Test
  include Cuecard::Minitest

  def test_classifies_ticket_using_schema
    client = Anthropic::Client.new(api_key: "cuecard-test-key", max_retries: 0)

    msg = client.messages.create(
      model: "claude-sonnet-4-6",
      max_tokens: 128,
      messages: [{ role: "user", content: "My checkout page crashed" }],
      output_config: {
        format: {
          type: "json_schema",
          schema: {
            type: "object",
            properties: {
              category: { type: "string", enum: %w[billing bug question] },
              summary: { type: "string" }
            },
            required: %w[category summary]
          }
        }
      }
    )

    parsed = JSON.parse(msg.content.first.text)
    assert_includes %w[billing bug question], parsed["category"]
    assert_llm_called times: 1, provider: :anthropic, model: /sonnet/
  end
end
```

## Available Helpers

| Helper | Description |
| --- | --- |
| `cuecard.on_schema(properties:, name:)` | Override reply when a request carries a matching JSON Schema |
| `cuecard.on_tool(name, after_result: false)` | Return a `tool_use` / `function_call` when that tool is offered |
| `cuecard.on_prompt(regexp_or_string)` | Match concatenated user message text |
| `cuecard.on_model(regexp_or_string)` | Match the requested model ID |
| `cuecard.on_provider(sym)` | Match `:anthropic`, `:openai`, `:gemini`, or a custom provider |
| `cuecard.overload_next!(n = 1)` | Queue `n` overload errors (`529` Anthropic / `503` OpenAI & Gemini) |
| `cuecard.rate_limit_next!(n = 1, retry_after: 2)` | Queue `n` HTTP `429` errors with `Retry-After` |
| `cuecard.fail_next!(status, message)` | Queue a custom HTTP error |
| `cuecard.requests` / `cuecard.last_request` | Inspect normalized `Cuecard::Request` objects |

## Assertions

- `assert_llm_called(times: nil, provider: nil, model: nil, prompt: nil, tool: nil, endpoint: nil)`
- `assert_llm_not_called(provider: nil, model: nil, prompt: nil, tool: nil, endpoint: nil)`
- `assert_llm_tool_called(tool_name, times: nil)`

## Real-API Safety Guard

`Cuecard::Minitest` automatically enables `Cuecard::Guard` when `Cuecard.config.real_call_guard` is `true` (default). Any accidental unstubbed call to `api.anthropic.com`, `api.openai.com`, or `generativelanguage.googleapis.com` raises `Cuecard::RealCallBlockedError` unless you opt in with `REAL_LLM=1` (or `REAL_ANTHROPIC=1`, `REAL_OPENAI=1`, `REAL_GEMINI=1`).
