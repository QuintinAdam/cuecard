# Custom Cue Card Responders

When a JSON Schema cannot express a business invariant (for example, returning unique suggestions not shown in previous turns), register a **Cue Card** responder. The exact same DSL works in Minitest, RSpec, and `config/cuecard.rb`.

## Matchers

```ruby
on_schema(properties: %w[label summary], name: "Ticket") do |req|
  { label: "bug", summary: "Reproduced on #{req.model}" }
end

on_tool("lookup_order") do |_req|
  Cuecard.tool_call("lookup_order", order_id: "ORD-1001")
end

on_prompt(/refund/i, once: true) do |_req|
  "Your refund has been queued."
end

on_model(/haiku/) { "Fast deterministic answer." }
on_provider(:gemini) { "Hello from Gemini Cuecard." }

on(provider: :anthropic, model: /sonnet/, prompt: /invoice/i, times: 2) do
  { status: "paid" }
end
```

## Return Value Coercion

- `Hash` or `Array` → JSON response (`Cuecard.json(...)`)
- `String` → Text response (`Cuecard.text(...)`)
- `Cuecard.tool_call("name", order_id: "1")` → Tool call (accepts either a positional Hash or kwargs)
- `Cuecard.tool_calls([...])` → Multiple parallel tool calls
- `Cuecard.error(status, message, retry_after: nil)` → Provider-authentic error envelope
- `nil` → Fall through to schema synthesis / default reply

## Precedence & Lifetimes

- **LIFO order:** The most recently registered matching Cue Card wins, so test-local overrides cleanly beat defaults from `config/cuecard.rb`.
- **`once: true` / `times: n`:** Automatically expires after matching `n` requests.
- **Tool loop protection:** `on_tool` automatically skips once `req.has_tool_results?` is `true`, unless you pass `after_result: true`.
