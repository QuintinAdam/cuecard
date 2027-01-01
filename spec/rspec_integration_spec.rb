# frozen_string_literal: true

require_relative "spec_helper"

RSpec.describe Cuecard::RSpec do
  include described_class

  around do |example|
    saved_providers = Cuecard.config.providers.dup
    saved_guard = Cuecard.config.real_call_guard
    Cuecard.register_provider(SpecEchoProvider::Adapter.new)
    example.run
  ensure
    Cuecard.config.providers.replace(saved_providers)
    Cuecard.config.real_call_guard = saved_guard
    Cuecard::Guard.disable!
    WebMock.reset!
  end

  def post_echo(model: "echo-1", prompt: "hello", tools: [])
    payload = { "model" => model, "messages" => [{ "role" => "user", "content" => prompt }] }
    payload["tools"] = tools unless tools.empty?

    uri = URI("https://echo.cuecard.test/v1/echo")
    req = Net::HTTP::Post.new(uri)
    req["content-type"] = "application/json"
    req.body = JSON.generate(payload)

    Net::HTTP.start(uri.host, uri.port, use_ssl: true) { |http| http.request(req) }
  end

  it "mounts WebMock and enables Cuecard::Guard automatically" do
    expect(Cuecard::Guard).to be_enabled
    response = post_echo(model: "echo-2", prompt: "hi")
    expect(response.code).to eq("200")
    expect(JSON.parse(response.body)["model"]).to eq("echo-2")
  end

  it "matches received requests with chainable filters and counts" do
    post_echo(model: "echo-fast", prompt: "summarize order")
    post_echo(model: "echo-pro", prompt: "draft reply")

    expect(cuecard).to have_received_llm_request.twice
    expect(cuecard).to have_received_llm_request.at_least(2)
    expect(cuecard).to have_received_llm_request
      .once
      .with_provider(:echo)
      .with_model(/fast/)
      .with_prompt(/summarize/)
      .with_endpoint(:echo)
    expect(cuecard).not_to have_received_llm_request.with_provider(:anthropic)
    expect(cuecard).not_to have_received_llm_request.with_prompt(/missing/)
  end

  it "matches tool calls with chainable counts" do
    tools = [{ "name" => "lookup_order", "input_schema" => { "type" => "object" } }]
    cuecard.on_tool("lookup_order") { Cuecard.tool_call("lookup_order", { order_id: "ORD-9" }) }

    post_echo(prompt: "where is order", tools: tools)
    post_echo(prompt: "check again", tools: tools)

    expect(cuecard).to have_called_llm_tool("lookup_order")
    expect(cuecard).to have_called_llm_tool("lookup_order").twice
    expect(cuecard).not_to have_called_llm_tool("lookup_order").once
    expect(cuecard).not_to have_called_llm_tool("other_tool")
    expect(cuecard).to have_received_llm_request.twice.with_tool("lookup_order")
  end

  it "produces clear failure and negated failure messages" do
    post_echo(model: "echo-1", prompt: "ping")

    req_matcher = have_received_llm_request.twice.with_provider(:echo)
    expect(req_matcher.matches?(cuecard)).to be(false)
    expect(req_matcher.failure_message).to include("expected Cuecard to have received 2 LLM request(s)")
    expect(req_matcher.failure_message).to include("echo/echo-1")

    neg_req_matcher = have_received_llm_request.once.with_model("echo-1")
    expect(neg_req_matcher.matches?(cuecard)).to be(true)
    expect(neg_req_matcher.failure_message_when_negated)
      .to include("expected Cuecard not to have received 1 LLM request(s)")
    expect(neg_req_matcher.failure_message_when_negated).to include("echo/echo-1")

    tool_matcher = have_called_llm_tool("lookup_order").once
    expect(tool_matcher.matches?(cuecard)).to be(false)
    expect(tool_matcher.failure_message).to include("lookup_order")
    expect(tool_matcher.failure_message).to include("Called tools: (none)")
  end

  it "does not count offered-only tools as called tools" do
    tools = [{ "name" => "lookup_order", "input_schema" => { "type" => "object" } }]
    cuecard.on_prompt("plain") { Cuecard.text("no tool") }

    post_echo(prompt: "plain", tools: tools)
    expect(cuecard).not_to have_called_llm_tool("lookup_order")
    expect(cuecard).to have_received_llm_request.once.with_tool("lookup_order")
  end

  it "scopes responders per example while preserving global responders" do
    cuecard.app.responders.on_prompt(/always/, scoped: false) { Cuecard.text("global") }
    cuecard.on_prompt(/always/) { Cuecard.text("scoped") }

    expect(JSON.parse(post_echo(prompt: "always").body)["text"]).to eq("scoped")
    cuecard.reset!
    expect(JSON.parse(post_echo(prompt: "always").body)["text"]).to eq("global")
  end
end
