# frozen_string_literal: true

require_relative "spec_helper"
require "anthropic"
require "ruby_llm"

RSpec.describe "Cuecard real SDK integration" do
  include Cuecard::RSpec

  it "works end-to-end with Anthropic::Client and RSpec matchers" do
    cuecard.on_tool("lookup_order") { Cuecard.tool_call("lookup_order", order_id: "ORD-77") }

    client = Anthropic::Client.new(api_key: "cuecard-test-key", max_retries: 0)
    message = client.messages.create(
      model: "claude-sonnet-4-6",
      max_tokens: 128,
      messages: [{ role: "user", content: "Look up ORD-77" }],
      tools: [{
        name: "lookup_order",
        description: "Find order by ID",
        input_schema: { type: "object", properties: { order_id: { type: "string" } }, required: ["order_id"] }
      }]
    )

    expect(message.stop_reason).to eq(:tool_use)
    expect(cuecard).to have_received_llm_request.once.with_provider(:anthropic).with_model(/sonnet/)
    expect(cuecard).to have_called_llm_tool("lookup_order").once
  end

  it "streams Gemini replies through RubyLLM" do
    ctx = Cuecard.ruby_llm_context
    cuecard.on_prompt(/hello gemini/i) { "Gemini streamed cleanly." }

    output = +""
    ctx.chat(model: "gemini-3-flash-preview", provider: :gemini, assume_model_exists: true)
       .ask("Hello Gemini") { |chunk| output << chunk.content.to_s }

    expect(output).to eq("Gemini streamed cleanly.")
    expect(cuecard).to have_received_llm_request.once.with_provider(:gemini).with_model(/gemini-3/)
  end
end
