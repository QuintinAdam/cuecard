# frozen_string_literal: true

require_relative "test_helper"

class ResponderRegistryTest < Minitest::Test
  def setup
    @registry = Cuecard::ResponderRegistry.new
  end

  def build_request(**)
    Cuecard::Request.new(provider: :anthropic, endpoint: :messages, model: "claude-sonnet-4-6", **)
  end

  def test_lifo_precedence_and_times
    @registry.on_prompt(/hello/) { "global" }
    @registry.on_prompt(/hello/, once: true) { "override" }

    req = build_request(messages: [{ role: "user", content: "hello world" }])
    assert_equal "override", @registry.match(req).handler.call(req)
    assert_equal "global", @registry.match(req).handler.call(req)
  end

  def test_on_schema_matcher
    @registry.on_schema(properties: %w[label summary], name: "ticket") { { ok: true } }

    non_match = build_request(schema: { "properties" => { "label" => {} } }, schema_name: "ticket")
    match = build_request(schema: { "properties" => { "label" => {}, "summary" => {}, "extra" => {} } },
                          schema_name: "ticket")

    assert_nil @registry.match(non_match)
    refute_nil @registry.match(match)
  end

  def test_on_tool_skips_when_tool_results_present_unless_after_result
    @registry.on_tool("lookup_order") { "call tool" }

    first_turn = build_request(tools: [{ name: "lookup_order" }], has_tool_results: false)
    second_turn = build_request(tools: [{ name: "lookup_order" }], has_tool_results: true)

    refute_nil @registry.match(first_turn)
    assert_nil @registry.match(second_turn)

    @registry.on_tool("lookup_order", after_result: true) { "final answer" }
    assert_equal "final answer", @registry.match(second_turn).handler.call(second_turn)
  end

  def test_reset_scoped_preserves_global_responders
    @registry.on_provider(:anthropic) { "global" }
    @registry.on_provider(:anthropic, scoped: true) { "scoped" }

    assert_equal 2, @registry.size
    @registry.reset_scoped!
    assert_equal 1, @registry.size
    assert_equal "global", @registry.match(build_request).handler.call(build_request)
  end

  def test_times_must_be_positive_and_schema_reads_refs_and_all_of
    assert_raises(ArgumentError) { @registry.on_prompt("hi", times: 0) { "never" } }
    assert_raises(ArgumentError) { @registry.on_request(times: -1) { "never" } }

    @registry.on_schema(properties: %w[id title]) { "matched" }
    schema = {
      "$defs" => { "base" => { "type" => "object", "properties" => { "id" => { "type" => "integer" } } } },
      "allOf" => [{ "$ref" => "#/$defs/base" }, { "properties" => { "title" => { "type" => "string" } } }]
    }
    req = build_request(schema: schema)
    assert_equal "matched", @registry.match(req).handler.call(req)
  end
end
