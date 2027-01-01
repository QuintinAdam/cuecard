# frozen_string_literal: true

require_relative "test_helper"
require "cuecard/minitest"
require "anthropic"
require "ruby_llm"
require "openai" if RUBY_VERSION >= "3.3"

class WeatherTool < RubyLLM::Tool
  description "Look up current weather for a city"
  parameter :city, description: "City name"

  def execute(city:)
    "22C and sunny in #{city}"
  end
end

class SdkIntegrationTest < Minitest::Test
  include Cuecard::Minitest

  def anthropic_client
    Anthropic::Client.new(api_key: "cuecard-test-key", max_retries: 0)
  end

  def summary_schema
    {
      type: "object",
      properties: { summary: { type: "string" }, score: { type: "integer", minimum: 1, maximum: 10 } },
      required: %w[summary score],
      additionalProperties: false
    }
  end

  def test_anthropic_sdk_text_and_structured_output
    client = anthropic_client
    cuecard.on_prompt(/hello claude/i, once: true) { "Hello from Cuecard!" }

    msg = client.messages.create(
      model: "claude-sonnet-4-6", max_tokens: 128,
      messages: [{ role: "user", content: "Hello Claude" }]
    )
    assert_equal "Hello from Cuecard!", msg.content.first.text

    structured = client.messages.create(
      model: "claude-sonnet-4-6", max_tokens: 128,
      messages: [{ role: "user", content: "Create summary" }],
      output_config: { format: { type: "json_schema", schema: summary_schema } }
    )
    parsed = JSON.parse(structured.content.first.text)
    assert_instance_of String, parsed["summary"]
    assert_includes 1..10, parsed["score"]
    assert_llm_called times: 2, provider: :anthropic
  end

  def test_anthropic_sdk_tool_use_streaming_and_errors
    client = anthropic_client
    cuecard.on_tool("lookup_order", once: true) { Cuecard.tool_call("lookup_order", order_id: "ORD-99") }
    tool_msg = client.messages.create(
      model: "claude-sonnet-4-6", max_tokens: 128,
      messages: [{ role: "user", content: "Find ORD-99" }],
      tools: [{ name: "lookup_order", description: "Find order",
                input_schema: { type: "object", properties: { order_id: { type: "string" } },
                                required: ["order_id"] } }]
    )
    assert_equal :tool_use, tool_msg.stop_reason
    assert_equal({ order_id: "ORD-99" }, tool_msg.content.find { |b| b.type == :tool_use }.input)

    cuecard.on_prompt(/stream now/i, once: true) { "Chunked studio reply." }
    stream = client.messages.stream(
      model: "claude-sonnet-4-6", max_tokens: 128,
      messages: [{ role: "user", content: "Stream now" }]
    )
    assert_equal "Chunked studio reply.", stream.text.to_a.join
    assert_equal "Chunked studio reply.", stream.accumulated_text

    cuecard.overload_next!(1)
    assert_raises(Anthropic::Errors::OverloadedError) do
      client.messages.create(model: "claude-sonnet-4-6", max_tokens: 64, messages: [{ role: "user", content: "hi" }])
    end

    cuecard.rate_limit_next!(1, retry_after: 2)
    assert_raises(Anthropic::Errors::RateLimitError) do
      client.messages.create(model: "claude-sonnet-4-6", max_tokens: 64, messages: [{ role: "user", content: "hi" }])
    end
  end

  if defined?(OpenAI::Client)
    def test_openai_sdk_responses_api_and_errors
      client = OpenAI::Client.new(api_key: "cuecard-test-key", max_retries: 0)
      cuecard.on_prompt(/responses hi/i, once: true) { "Responses hello!" }
      assert_equal "Responses hello!", client.responses.create(model: "gpt-4o", input: "Responses hi").output_text

      cuecard.on_prompt(/responses stream/i, once: true) { "Streamed via Responses." }
      stream = client.responses.stream(model: "gpt-4o", input: "Responses stream")
      assert_equal "Streamed via Responses.", stream.text.to_a.join

      cuecard.rate_limit_next!(1, retry_after: 1)
      assert_raises(OpenAI::Errors::RateLimitError) { client.responses.create(model: "gpt-4o", input: "hi") }
      assert_llm_called times: 3, provider: :openai
    end

    def test_openai_sdk_chat_completions_and_streaming
      client = OpenAI::Client.new(api_key: "cuecard-test-key", max_retries: 0)
      chat = client.chat.completions.create(
        model: "gpt-4o",
        messages: [{ role: "user", content: "Extract item" }],
        response_format: {
          type: "json_schema",
          json_schema: { name: "summary", strict: true, schema: summary_schema }
        }
      )
      assert_includes 1..10, JSON.parse(chat.choices.first.message.content)["score"]

      cuecard.on_prompt(/chat stream/i, once: true) { "Streamed via Chat." }
      chat_stream = client.chat.completions.stream(
        model: "gpt-4o", messages: [{ role: "user", content: "Chat stream" }],
        stream_options: { include_usage: true }
      )
      assert_equal "Streamed via Chat.", chat_stream.text.to_a.join
    end
  end

  def test_ruby_llm_anthropic_schema_and_tool_loop
    ctx = Cuecard.ruby_llm_context
    msg = ctx.chat(model: "claude-sonnet-4-6", provider: :anthropic, assume_model_exists: true)
             .with_schema(summary_schema).ask("Summarize this")
    assert_instance_of String, msg.parsed["summary"]
    assert_includes 1..10, msg.parsed["score"]

    cuecard.on_tool("weather") { Cuecard.tool_call("weather", city: "Tokyo") }
    cuecard.on_request(->(r) { r.provider == :anthropic && r.has_tool_results? }, once: true) do
      "It is 22C and sunny in Tokyo."
    end
    reply = ctx.chat(model: "claude-sonnet-4-6", provider: :anthropic, assume_model_exists: true)
               .with_tools(WeatherTool).ask("Weather in Tokyo?")
    assert_equal "It is 22C and sunny in Tokyo.", reply.content
    assert_llm_called provider: :anthropic, times: 3
  end

  def test_ruby_llm_openai_streaming
    ctx = Cuecard.ruby_llm_context
    cuecard.on_prompt(/openai responses stream/i, once: true) { "RubyLLM Responses OK" }
    chunks = []
    ctx.chat(model: "gpt-5.4-mini", provider: :openai, assume_model_exists: true)
       .ask("OpenAI responses stream") { |chunk| chunks << chunk.content.to_s }
    assert_equal "RubyLLM Responses OK", chunks.join

    chat_ctx = Cuecard.ruby_llm_context(openai_protocol: :chat_completions)
    cuecard.on_prompt(/openai chat stream/i, once: true) { "RubyLLM Chat OK" }
    chat_chunks = []
    chat_ctx.chat(model: "gpt-5.4-mini", provider: :openai, assume_model_exists: true)
            .ask("OpenAI chat stream") { |chunk| chat_chunks << chunk.content.to_s }
    assert_equal "RubyLLM Chat OK", chat_chunks.join
  end

  def test_ruby_llm_gemini_schema_and_streaming
    ctx = Cuecard.ruby_llm_context
    gemini_msg = ctx.chat(model: "gemini-3-flash-preview", provider: :gemini, assume_model_exists: true)
                    .with_schema(summary_schema).ask("Gemini summary")
    assert_instance_of String, gemini_msg.parsed["summary"]

    cuecard.on_prompt(/gemini stream/i, once: true) { "RubyLLM Gemini OK" }
    gem_chunks = []
    ctx.chat(model: "gemini-3-flash-preview", provider: :gemini, assume_model_exists: true)
       .ask("Gemini stream") { |chunk| gem_chunks << chunk.content.to_s }
    assert_equal "RubyLLM Gemini OK", gem_chunks.join
  end

  def test_sdk_embeddings_models_and_count_tokens
    anthropic = anthropic_client
    counted = anthropic.messages.count_tokens(
      model: "claude-sonnet-4-6",
      messages: [{ role: "user", content: "Count these tokens" }]
    )
    assert_operator counted.input_tokens, :>, 0

    if defined?(OpenAI::Client)
      openai = OpenAI::Client.new(api_key: "cuecard-test-key", max_retries: 0)
      emb = openai.embeddings.create(model: "text-embedding-3-small", input: "hello world")
      refute_empty emb.data.first.embedding
      models = openai.models.list
      refute_empty models.data
    end

    ctx = Cuecard.ruby_llm_context
    gem_emb = ctx.embed("hello gemini", model: "text-embedding-004", provider: :gemini, assume_model_exists: true)
    refute_empty gem_emb.vectors
  end
end
