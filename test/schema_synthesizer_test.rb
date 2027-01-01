# frozen_string_literal: true

require_relative "test_helper"

class SchemaSynthesizerTest < Minitest::Test
  def setup
    @synth = Cuecard::SchemaSynthesizer.new(seed: 123)
  end

  def test_deterministic_with_same_seed
    schema = {
      type: "object",
      properties: {
        name: { type: "string" },
        count: { type: "integer", minimum: 1, maximum: 50 },
        score: { type: "number", minimum: 0.0, maximum: 1.0 },
        active: { type: "boolean" }
      }
    }

    assert_equal @synth.synthesize(schema), @synth.synthesize(schema)
  end

  def test_const_enum_and_nullable_types
    schema = {
      "type" => "object",
      "properties" => {
        "kind" => { "const" => "invoice" },
        "tier" => { "enum" => %w[free pro enterprise] },
        "note" => { "type" => %w[null string] }
      }
    }

    result = @synth.synthesize(schema)
    assert_equal "invoice", result["kind"]
    assert_includes %w[free pro enterprise], result["tier"]
    assert_instance_of String, result["note"]
  end

  def test_defs_ref_and_cycle_protection
    schema = {
      "type" => "object",
      "$defs" => {
        "node" => {
          "type" => "object",
          "properties" => {
            "label" => { "type" => "string" },
            "next" => { "$ref" => "#/$defs/node" }
          }
        }
      },
      "properties" => {
        "root" => { "$ref" => "#/$defs/node" }
      }
    }

    result = @synth.synthesize(schema)
    assert_instance_of String, result.dig("root", "label")
    assert_nil result.dig("root", "next")
  end

  def test_all_of_any_of_one_of
    schema = {
      "allOf" => [
        { "type" => "object", "properties" => { "id" => { "type" => "integer", "minimum" => 10, "maximum" => 10 } } },
        { "type" => "object", "properties" => { "title" => { "type" => "string" } } }
      ]
    }
    merged = @synth.synthesize(schema)
    assert_equal 10, merged["id"]
    assert_instance_of String, merged["title"]

    union = { "anyOf" => [{ "type" => "null" }, { "type" => "string", "const" => "ok" }] }
    assert_equal "ok", @synth.synthesize(union)
  end

  def test_array_constraints_and_unique_items
    schema = {
      "type" => "array",
      "minItems" => 3,
      "maxItems" => 5,
      "uniqueItems" => true,
      "items" => { "type" => "integer", "minimum" => 1, "maximum" => 5 }
    }

    result = @synth.synthesize(schema)
    assert_equal 3, result.length
    assert_equal 3, result.uniq.length
    assert result.all?(Integer)
  end

  def test_string_length_and_formats
    schema = {
      "type" => "object",
      "properties" => {
        "email" => { "type" => "string", "format" => "email" },
        "uri" => { "type" => "string", "format" => "uri" },
        "date" => { "type" => "string", "format" => "date" },
        "ts" => { "type" => "string", "format" => "date-time" },
        "uuid" => { "type" => "string", "format" => "uuid" },
        "ipv4" => { "type" => "string", "format" => "ipv4" },
        "long" => { "type" => "string", "minLength" => 20 },
        "short" => { "type" => "string", "maxLength" => 3 }
      }
    }

    result = @synth.synthesize(schema)
    assert_match(/\A[^@]+@example\.com\z/, result["email"])
    assert_match(%r{\Ahttps://example\.com/}, result["uri"])
    assert_match(/\A\d{4}-\d{2}-\d{2}\z/, result["date"])
    assert_match(/\A\d{4}-\d{2}-\d{2}T\d{2}:00:00Z\z/, result["ts"])
    assert_match(/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/, result["uuid"])
    assert_match(/\A192\.0\.2\.\d+\z/, result["ipv4"])
    assert_operator result["long"].length, :>=, 20
    assert_operator result["short"].length, :<=, 3
  end

  def test_gemini_uppercase_openapi_types
    schema = {
      "type" => "OBJECT",
      "properties" => {
        "items" => {
          "type" => "ARRAY",
          "items" => { "type" => "STRING" }
        },
        "count" => { "type" => "INTEGER", "minimum" => 5, "maximum" => 5 },
        "ok" => { "type" => "BOOLEAN" }
      }
    }

    result = @synth.synthesize(schema)
    assert_equal 5, result["count"]
    assert_instance_of Array, result["items"]
    assert_instance_of String, result["items"].first
    assert_includes [true, false], result["ok"]
  end
end
