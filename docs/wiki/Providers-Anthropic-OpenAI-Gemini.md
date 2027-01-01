# Providers: Anthropic, OpenAI & Gemini

Cuecard mirrors real provider wire contracts verified against `anthropic 2.25.0`, `openai 1.21.1`, `ruby_llm 2.3.0`, and the Google Gemini `v1beta` REST API.

| Provider | Endpoints | Structured Outputs | Tools | Overload / Rate Limit |
| --- | --- | --- | --- | --- |
| **Anthropic** | `POST /v1/messages` | `output_config.format.schema` (+ legacy `output_format`) | `tools` / `tool_choice` → `tool_use` | `529 overloaded_error` / `429 rate_limit_error` |
| **OpenAI Responses** | `POST /v1/responses` | `text.format.schema` | flat `tools` → `function_call` | `503 service_unavailable_error` / `429 rate_limit_exceeded` |
| **OpenAI Chat Completions** | `POST /v1/chat/completions` | `response_format.json_schema.schema` / `json_object` | nested `tools[].function` → `tool_calls` | `503 service_unavailable_error` / `429 rate_limit_exceeded` |
| **Google Gemini** | `POST /v1beta/models/:model:generateContent`<br>`:streamGenerateContent` | `responseJsonSchema` & uppercase `responseSchema` | `functionDeclarations` → `functionCall` | `503 UNAVAILABLE` / `429 RESOURCE_EXHAUSTED` + `RetryInfo` |

## Streaming Details

- **Anthropic SSE:** Every frame includes an `event:` line (`message_start` → `content_block_start` → `ping` → `content_block_delta` → `content_block_stop` → `message_delta` → `message_stop`).
- **OpenAI Responses SSE:** Always starts with `event: response.created` (`output: []`) and emits monotonically increasing `sequence_number` values ending with `response.completed`.
- **OpenAI Chat Completions SSE:** `data:`-only chunks with `object: "chat.completion.chunk"`, optional usage chunk when `stream_options.include_usage: true`, terminated by `data: [DONE]`.
- **Gemini Streaming:** Returns `text/event-stream` (`data: {...}\n\n`, final `finishReason: "STOP"`) when `?alt=sse` is present, or a JSON array otherwise.

See [`docs/PROVIDER_MATRIX.md`](https://github.com/QuintinAdam/cuecard/blob/main/docs/PROVIDER_MATRIX.md) for full JSON payload examples.
