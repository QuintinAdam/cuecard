# frozen_string_literal: true

require_relative "../test_helper"
require "cuecard/providers/openai_compatible"

class OpenAICompatibleProviderTest < Minitest::Test
  class CustomGateway < Cuecard::Providers::OpenAICompatible
    def name
      :custom_gateway
    end

    def base_urls
      ["https://gateway.example.com/v1"]
    end
  end

  def setup
    @state_dir = Dir.mktmpdir("cuecard-oai-compat")
  end

  def teardown
    FileUtils.remove_entry(@state_dir) if @state_dir && File.exist?(@state_dir)
  end

  def build_mock(provider)
    app = Cuecard::App.new(providers: [provider], state_dir: @state_dir, delay: 0, seed: 5)
    [app, Rack::MockRequest.new(Rack::Lint.new(app))]
  end

  def test_default_subclass_and_custom_name
    provider = CustomGateway.new
    app, mock = build_mock(provider)
    app.responders.on_provider(:custom_gateway) { Cuecard.text("Gateway ok") }

    assert provider.match?("POST", "/v1/chat/completions")
    assert provider.match?("POST", "/v1/responses")
    assert_equal ["POST /v1/chat/completions", "POST /v1/responses", "POST /v1/responses/input_tokens",
                  "POST /v1/embeddings", "GET /v1/models"],
                 provider.endpoint_descriptions

    res = mock.post("/v1/chat/completions",
                    "CONTENT_TYPE" => "application/json",
                    input: JSON.generate(model: "llama-3", messages: [{ role: "user", content: "hi" }]))
    assert_equal 200, res.status
    assert_equal :custom_gateway, app.recorder.last_request.provider
    assert_equal "Gateway ok", JSON.parse(res.body).dig("choices", 0, "message", "content")
  end

  def test_custom_path_prefix_and_streaming
    groq = Cuecard::Providers::OpenAICompatible.new(
      name: :groq,
      base_urls: ["https://api.groq.com/openai/v1"],
      path_prefix: "/openai/v1"
    )
    app, mock = build_mock(groq)
    app.responders.on_prompt("hi") { Cuecard.text("Groq speed") }

    assert groq.match?("POST", "/openai/v1/chat/completions")
    assert groq.match?("POST", "/openai/v1/responses")
    refute groq.match?("POST", "/v1/chat/completions")

    res = mock.post("/openai/v1/chat/completions",
                    "CONTENT_TYPE" => "application/json",
                    input: JSON.generate(model: "mixtral", stream: true, messages: [{ role: "user", content: "hi" }]))
    assert_equal 200, res.status
    assert_equal "text/event-stream", res.headers["content-type"]
    assert_equal :groq, app.recorder.last_request.provider
    assert_includes res.body, "data: [DONE]\n\n"
  end
end
