# Provider Contract Matrix

> Verified in Phase 0 against live upstream Ruby SDK specs and official REST documentation:
> - `anthropic` **`2.25.0`** (`anthropics/anthropic-sdk-ruby`)
> - `openai` **`1.21.1`** (`openai/openai-ruby`)
> - `ruby-openai` **`8.3.0`** (`alexrudall/ruby-openai`)
> - `ruby_llm` **`2.3.0`** (`crmne/ruby_llm`)
> - Google Gemini `v1beta` REST API (`generateContent` / `streamGenerateContent`)

## 1. At-a-Glance Comparison

| Capability | Anthropic Messages | OpenAI Responses | OpenAI Chat Completions | Google Gemini `v1beta` |
| --- | --- | --- | --- | --- |
| **Endpoint** | `POST /v1/messages`, `POST /v1/messages/count_tokens`, `GET /v1/models` | `POST /v1/responses`, `POST /v1/responses/input_tokens`, `GET /v1/models` | `POST /v1/chat/completions`, `POST /v1/embeddings`, `GET /v1/models` | `POST /v1beta/models/:model:generateContent`<br>`POST /v1beta/models/:model:streamGenerateContent`<br>`:embedContent`, `:batchEmbedContents`, `:countTokens`, `GET /v1beta/models` |
| **Default Base URL** | `https://api.anthropic.com` (no `/v1`) | `https://api.openai.com/v1` | `https://api.openai.com/v1` | `https://generativelanguage.googleapis.com/v1beta` |
| **Auth Accepted** | `x-api-key` **and** `Authorization: Bearer` | `Authorization: Bearer` | `Authorization: Bearer` | `x-goog-api-key` **and** `?key=` query param |
| **Version Header** | Accepts `2023-06-01`, `2026-10-21`, or any | Optional (`OpenAI-Organization`, `OpenAI-Project`) | Optional | N/A |
| **Structured Output Schema** | `output_config.format.schema` (GA)<br>`output_format.schema` (legacy beta) | `text.format.schema` (`type: "json_schema"`) | `response_format.json_schema.schema`<br>`response_format: { type: "json_object" }` | `generationConfig.responseJsonSchema` (JSON Schema)<br>`generationConfig.responseSchema` (OpenAPI 3.03 UPPERCASE)<br>+ snake_case variants |
| **Tool Declarations** | `tools[].{name, description, input_schema}` | `tools[].{type: "function", name, description, parameters}` (flat) | `tools[].{type: "function", function: {name, description, parameters}}` (nested) | `tools[].functionDeclarations[].{name, description, parametersJsonSchema \| parameters}` |
| **Tool Choice** | `{type: "auto"\|"any"\|"none"\|"tool", name}` | `"auto"\|"required"\|"none"\|{type: "function", name}` | `"auto"\|"required"\|"none"\|{type: "function", function: {name}}` | `toolConfig.functionCallingConfig.{mode, allowedFunctionNames}` (case-insensitive) |
| **Response Tool Block** | `content[].{type: "tool_use", id, name, input}` (`Hash`), `stop_reason: "tool_use"` | `output[].{type: "function_call", call_id, name, arguments}` (JSON `String`), `status: "completed"` | `choices[0].message.tool_calls[].{id, type: "function", function: {name, arguments}}` (JSON `String`), `finish_reason: "tool_calls"` | `candidates[0].content.parts[].{functionCall: {name, args}}` (`Hash`), `finishReason: "STOP"` |
| **SSE Content-Type** | `text/event-stream` | `text/event-stream` | `text/event-stream` | `text/event-stream` (`?alt=sse`)<br>`application/json` array (no `alt=sse`) |
| **SSE Event Line** | **Required** (`event: <name>`) | **Required** (`event: <name>`) | None (`data:` only) | None (`data:` only) |
| **SSE Terminal Signal** | `event: message_stop` | `event: response.completed` | `data: [DONE]` | Chunk with `finishReason: "STOP"` |
| **Overload Fault** | `529 overloaded_error` | `503 server_error` (`code: "server_is_overloaded"`) | `503 server_error` (`code: "server_is_overloaded"`) | `503 UNAVAILABLE` |
| **Rate Limit Fault** | `429 rate_limit_error` + `retry-after` | `429 rate_limit_error` + `retry-after` | `429 rate_limit_error` + `retry-after` | `429 RESOURCE_EXHAUSTED` + `google.rpc.RetryInfo` |
| **Bad Request Fault** | `400 invalid_request_error` | `400 invalid_request_error` | `400 invalid_request_error` | `400 INVALID_ARGUMENT` |
| **Request ID Header** | `request-id` | `x-request-id` | `x-request-id` | Optional |

## 2. Exact Streaming Sequences

### 2.1 Anthropic Messages SSE
Every frame **must** include an `event:` line (`anthropic` v2.25.0 silently drops frames missing `event:`). Terminated by `event: message_stop` with trailing `\n\n`.

- **Text:** `message_start` → `content_block_start` (`type: "text"`) → `ping` → `content_block_delta` (`text_delta`…) → `content_block_stop` → `message_delta` (`stop_reason: "end_turn"`, `usage.output_tokens`) → `message_stop`.
- **Tool Use:** `message_start` → `content_block_start` (`type: "tool_use"`, `id`, `name`, `input: {}`) → `ping` → `content_block_delta` (`input_json_delta` with `partial_json`…) → `content_block_stop` → `message_delta` (`stop_reason: "tool_use"`) → `message_stop`.
- `anthropic` v2.25.0 automatically JSON-parses accumulated `partial_json` into `block.input` on `content_block_stop`.

### 2.2 OpenAI Responses SSE
Every frame includes `event: <type>` and monotonically increasing `sequence_number` (`0, 1, 2, ...`). **No** `data: [DONE]` sentinel.
- **`openai` v1.21.1 invariant:** `client.responses.stream` strictly requires the **first event** to be `response.created` with `response.output: []`, followed by `response.output_item.added` (and `response.content_part.added` for text) before deltas.
- **Text:** `response.created` → `response.in_progress` → `response.output_item.added` → `response.content_part.added` → `response.output_text.delta`… → `response.output_text.done` → `response.content_part.done` → `response.output_item.done` → `response.completed`.
- **Function Call:** `response.created` → `response.in_progress` → `response.output_item.added` (`type: "function_call"`, `call_id`, `name`, `arguments: ""`) → `response.function_call_arguments.delta`… → `response.function_call_arguments.done` → `response.output_item.done` → `response.completed`.

### 2.3 OpenAI Chat Completions SSE
`data: {...}\n\n` frames only (no `event:` line), `object: "chat.completion.chunk"`, terminated by `data: [DONE]\n\n`.
- **Text:** initial role/empty-content chunk → `delta.content` chunks… → final chunk with `finish_reason: "stop"` → optional `choices: []` usage chunk **only when** `stream_options.include_usage: true` → `data: [DONE]`.
- **Tool Calls:** initial chunk with `delta.tool_calls[{index, id, type: "function", function: {name, arguments: ""}}]` → argument fragment chunks → `finish_reason: "tool_calls"` → optional usage chunk → `data: [DONE]`.

### 2.4 Google Gemini `streamGenerateContent`
- **SSE Mode (`?alt=sse`, used by `ruby_llm`):** `Content-Type: text/event-stream`, `data: <GenerateContentResponse>\n\n` frames with no `event:` line and no `[DONE]` sentinel. Last frame sets `candidates[0].finishReason: "STOP"` and final `usageMetadata`.
- **JSON Array Mode (no `alt=sse`):** `Content-Type: application/json; charset=UTF-8`, streams a valid JSON array `[chunk1, chunk2]`.

## 3. Authentic Error Envelopes

### Anthropic (`request-id` header)
```json
{
  "type": "error",
  "error": {
    "type": "overloaded_error",
    "message": "Overloaded"
  },
  "request_id": "req_cuecard_..."
}
```

### OpenAI (`x-request-id` header)
```json
{
  "error": {
    "message": "Rate limit reached. Please try again in 2s.",
    "type": "rate_limit_error",
    "param": null,
    "code": "rate_limit_exceeded"
  }
}
```

### Google Gemini (`google.rpc.Status`)
```json
{
  "error": {
    "code": 429,
    "message": "You exceeded your current quota.",
    "status": "RESOURCE_EXHAUSTED",
    "details": [
      {
        "@type": "type.googleapis.com/google.rpc.RetryInfo",
        "retryDelay": "2s"
      }
    ]
  }
}
```
Note: `ruby_llm`'s `RetryInfo` parser specifically reads `error.details[].retryDelay` matching `/\A\d+(\.\d+)?s\z/`.

## 4. `RubyLLM` v2.3.0 Integration Pitfalls & How Cuecard Solves Them

| # | `ruby_llm` v2.3.0 Behavior / Pitfall | How Cuecard Handles It |
| --- | --- | --- |
| 1 | `configured_api_base` raises `ConfigurationError` if base URL includes endpoint path suffix (e.g. `/v1/messages`, `/v1/chat/completions`, `/models/...`). | `Cuecard.configure_ruby_llm!` sets exact canonical bases: Anthropic → `http://host:port`, OpenAI → `http://host:port/v1`, Gemini → `http://host:port/v1beta`. |
| 2 | Assigning `""` or whitespace to any config option stores `nil`, triggering `ensure_configured!` failures. | Always configures non-blank dummy keys (`"cuecard-test-key"`). |
| 3 | Faraday `JsonResponse` runs on `Content-Type` matching `/\bjson$/`: non-streaming without `application/json` stays a raw String; streaming **with** `application/json` crashes `JSON.parse`. | Strict `content-type: application/json` for non-streaming/errors and `content-type: text/event-stream` for SSE streaming across every provider. |
| 4 | `EventStreamParser` requires a trailing blank line (`\n\n`) on **every** SSE event including the last, and `require_finished_stream` raises if no terminal event was seen. | `Cuecard::SSE` enforces `\n\n` framing and every provider always emits its exact terminal event. |
| 5 | Default `max_retries = 3` retries `429`/`500`/`502..504`/`529` with backoff; default `model_registry_file` reads/writes `~/.cache/ruby_llm/models.json`. | `Cuecard.configure_ruby_llm!` defaults `max_retries: 0` and `model_registry_file: nil` in test mode (overridable). |
| 6 | In `ruby_llm` 2.x, OpenAI's default protocol switched from `:chat_completions` to `:responses` (audio/search models still use `:chat_completions`). | Cuecard supports **both** `/v1/responses` and `/v1/chat/completions` identically out of the box. |
| 7 | `ruby-openai` accepts `uri_base:` with or without `/v1`; official `openai` requires `/v1`. | Cuecard mounts `/v1/responses` and `/v1/chat/completions` cleanly (plus notes base URL format in docs). |

## 5. Extending with Custom Providers

Subclass `Cuecard::Providers::Base` (or `Cuecard::Providers::OpenAICompatible` for Groq, Together, DeepSeek, Ollama, LM Studio, vLLM, etc.):

```ruby
class MyGateway < Cuecard::Providers::OpenAICompatible
  def name = :my_gateway
  def base_urls = ["https://gateway.example.com/v1"]
end

Cuecard.register_provider(MyGateway.new)
```
