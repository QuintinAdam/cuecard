# Providers: Anthropic, OpenAI & Gemini

Cuecard mirrors real provider wire contracts verified against `anthropic 2.25.0`, `openai 1.21.1`, `ruby_llm 2.3.0`, and the Google Gemini `v1beta` REST API.

| Provider | Endpoints | Structured Outputs | Tools | Overload / Rate Limit |
| --- | --- | --- | --- | --- |
| **Anthropic** | `POST /v1/messages`, `/count_tokens`, `GET /v1/models` | `output_config.format.schema` (+ legacy `output_format`) | `tools` / `tool_choice` → `tool_use` | `529 overloaded_error` / `429 rate_limit_error` |
| **OpenAI Responses** | `POST /v1/responses`, `/input_tokens`, `GET /v1/models` | `text.format.schema` | flat `tools` → `function_call` | `503 server_error` / `429 rate_limit_error` (`rate_limit_exceeded`) |
| **OpenAI Chat Completions** | `POST /v1/chat/completions`, `/embeddings`, `GET /v1/models` | `response_format.json_schema.schema` / `json_object` | nested `tools[].function` → `tool_calls` | `503 server_error` / `429 rate_limit_error` (`rate_limit_exceeded`) |
| **Google Gemini** | `POST /v1beta/models/:model:generateContent`<br>`:streamGenerateContent`, `:embedContent`, `:batchEmbedContents`, `:countTokens`, `GET /v1beta/models` | `responseJsonSchema` & uppercase `responseSchema` | `functionDeclarations` → `functionCall` | `503 UNAVAILABLE` / `429 RESOURCE_EXHAUSTED` + `RetryInfo` |

## Streaming Details

- **Anthropic SSE:** Every frame includes an `event:` line (`message_start` → `content_block_start` → `ping` → `content_block_delta` → `content_block_stop` → `message_delta` → `message_stop`).
- **OpenAI Responses SSE:** Always starts with `event: response.created` (`output: []`) and emits monotonically increasing `sequence_number` values ending with `response.completed`.
- **OpenAI Chat Completions SSE:** `data:`-only chunks with `object: "chat.completion.chunk"`, optional usage chunk when `stream_options.include_usage: true`, terminated by `data: [DONE]`.
- **Gemini Streaming:** Returns `text/event-stream` (`data: {...}\n\n`, final `finishReason: "STOP"`) when `?alt=sse` is present, or a JSON array otherwise.

See [`docs/PROVIDER_MATRIX.md`](https://github.com/QuintinAdam/cuecard/blob/main/docs/PROVIDER_MATRIX.md) for full JSON payload examples.
