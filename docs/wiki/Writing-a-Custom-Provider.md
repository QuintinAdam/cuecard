# Writing a Custom Provider

Cuecard ships a reusable `Cuecard::Providers::OpenAICompatible` base class for gateways like Ollama, Groq, Together, DeepSeek, OpenRouter, or vLLM, plus `Cuecard::Providers::Base` for completely custom protocols.

## Option 1: OpenAI-Compatible Gateway

```ruby
class GroqProvider < Cuecard::Providers::OpenAICompatible
  def name
    :groq
  end

  def base_urls
    ["https://api.groq.com/openai/v1"]
  end
end

Cuecard.register_provider(GroqProvider.new)
```

Or pass options directly without subclassing:

```ruby
Cuecard.register_provider(
  Cuecard::Providers::OpenAICompatible.new(
    name: :ollama,
    base_urls: ["http://localhost:11434/v1"],
    path_prefix: "/v1"
  )
)
```

## Option 2: Custom Protocol (`Cuecard::Providers::Base`)

Implement these methods on a subclass of `Cuecard::Providers::Base`:

1. `name` → Symbol (e.g. `:bedrock`)
2. `base_urls` → Array of base URL strings for WebMock mounting
3. `match?(method, path)` → Boolean
4. `parse_request(env, body_hash)` → `Cuecard::Request`
5. `format_response(request, response)` → Rack triple `[status, headers, body]`
6. `format_stream(request, response, delay:, chunk_count:)` → Rack SSE triple
7. `format_error(status:, type:, message:, code: nil, retry_after: nil, request_id: nil)` → Rack error triple

Always use **all-lowercase header keys** and validate every response with `Rack::Lint` in your tests.
