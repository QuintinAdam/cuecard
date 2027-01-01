# RSpec Guide

Include `Cuecard::RSpec` globally in `spec_helper.rb` or inside individual example groups.

## Setup

```ruby
# spec/spec_helper.rb
require "cuecard/rspec"

RSpec.configure do |config|
  config.include Cuecard::RSpec
end
```

## Example Usage

```ruby
RSpec.describe OrderAssistant do
  it "retries rate limits and invokes lookup_order" do
    cuecard.rate_limit_next!(1, retry_after: 1)
    cuecard.on_tool("lookup_order") do
      Cuecard.tool_call("lookup_order", order_id: "ORD-42")
    end

    described_class.call("Where is order ORD-42?")

    expect(cuecard).to have_received_llm_request.times(2).with_provider(:anthropic).with_model(/sonnet/)
    expect(cuecard).to have_called_llm_tool("lookup_order").once
  end

  it "skips LLM calls for cached answers" do
    described_class.call("cached prompt")
    expect(cuecard).not_to have_received_llm_request
  end
end
```

## Available Matchers

### `have_received_llm_request`

Chainable qualifiers:
- `.times(n)`
- `.once` / `.twice`
- `.at_least(n)`
- `.with_provider(:anthropic | :openai | :gemini)`
- `.with_endpoint(:messages | :responses | :chat_completions | :generate_content)`
- `.with_model(string_or_regexp)`
- `.with_prompt(string_or_regexp)`
- `.with_tool(tool_name)`

### `have_called_llm_tool(tool_name)`

Chainable qualifiers:
- `.times(n)` / `.once` / `.twice`

Failure messages print the actual recorded requests so debugging mismatches takes seconds.
