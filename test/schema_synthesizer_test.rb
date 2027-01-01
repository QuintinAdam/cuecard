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

  def test_circular_ref_inside_all_of_terminates
    self_cycle = { "$defs" => { "a" => { "allOf" => [{ "$ref" => "#/$defs/a" }] } },
                   "allOf" => [{ "$ref" => "#/$defs/a" }] }
    assert_nil @synth.synthesize(self_cycle)["missing"] if @synth.synthesize(self_cycle).is_a?(Hash)

    mutual = {
      "$defs" => {
        "a" => { "allOf" => [{ "$ref" => "#/$defs/b" }, { "properties" => { "x" => { "type" => "integer" } } }] },
        "b" => { "allOf" => [{ "$ref" => "#/$defs/a" }, { "properties" => { "y" => { "type" => "string" } } }] }
      },
      "allOf" => [{ "$ref" => "#/$defs/a" }]
    }
    res = @synth.synthesize(mutual)
    assert_instance_of Integer, res["x"]
    assert_instance_of String, res["y"]
  end

  def test_all_of_intersection_and_combinator_siblings
    enum_schema = { "allOf" => [{ "enum" => %w[a b] }, { "enum" => %w[b c] }] }
    assert_equal ["b"], (1..10).map { |seed| @synth.synthesize(enum_schema, seed: seed) }.uniq

    bound_schema = {
      "allOf" => [
        { "type" => "integer", "minimum" => 10, "maximum" => 12 },
        { "type" => "integer", "minimum" => 5, "maximum" => 20 }
      ]
    }
    (1..20).each { |seed| assert_includes 10..12, @synth.synthesize(bound_schema, seed: seed) }

    combo = {
      "allOf" => [
        { "type" => "object", "properties" => { "id" => { "const" => 1 } } },
        { "anyOf" => [{ "type" => "object", "properties" => { "kind" => { "const" => "a" } } }] }
      ]
    }
    assert_equal({ "id" => 1, "kind" => "a" }, @synth.synthesize(combo))
  end

  def test_ref_siblings_and_json_pointer_edge_cases
    schema = {
      "$defs" => {
        "base" => { "type" => "integer", "minimum" => 1 },
        "a b" => { "const" => "spaced" },
        "" => { "const" => "empty-key" },
        "arr" => [{ "const" => "zero" }]
      },
      "type" => "object",
      "properties" => {
        "override" => { "$ref" => "#/$defs/base", "minimum" => 100, "maximum" => 100 },
        "pct" => { "$ref" => "#/$defs/a%20b" },
        "empty" => { "$ref" => "#/$defs/" },
        "indexed" => { "$ref" => "#/$defs/arr/0" },
        "bad_ref" => { "anyOf" => [{ "$ref" => 123 }, { "const" => "fallback" }] },
        "shadow" => { "anyOf" => [], "oneOf" => [{ "const" => "picked" }] }
      }
    }
    res = @synth.synthesize(schema)
    assert_equal 100, res["override"]
    assert_equal "spaced", res["pct"]
    assert_equal "empty-key", res["empty"]
    assert_equal "zero", res["indexed"]
    assert_equal "fallback", res["bad_ref"]
    assert_equal "picked", res["shadow"]
  end

  def test_array_items_false_tuples_and_unique_constraints
    assert_equal [], @synth.synthesize({ "type" => "array", "items" => false })
    assert_equal [], @synth.synthesize({ "type" => "array", "maxItems" => -3 })

    tuple = @synth.synthesize({
                                "type" => "array",
                                "prefixItems" => [{ "const" => "first" }, { "const" => 2 }],
                                "items" => false
                              })
    assert_equal ["first", 2], tuple

    enums = @synth.synthesize({ "type" => "array", "minItems" => 3, "uniqueItems" => true,
                                "items" => { "enum" => %w[a b c] } })
    assert_equal %w[a b c], enums.sort

    bounded_strs = @synth.synthesize({ "type" => "array", "minItems" => 3, "uniqueItems" => true,
                                       "items" => { "type" => "string", "minLength" => 5, "maxLength" => 5 } })
    assert_equal 3, bounded_strs.uniq.size
    assert(bounded_strs.all? { |s| s.length <= 5 })

    hosts = @synth.synthesize({ "type" => "array", "minItems" => 4, "uniqueItems" => true,
                                "items" => { "type" => "string", "format" => "hostname" } }, seed: 30)
    assert(hosts.all? { |h| h.end_with?(".example.com") })

    ints = @synth.synthesize({ "type" => "array", "minItems" => 3, "uniqueItems" => true,
                               "items" => { "type" => "integer", "minimum" => 1, "maximum" => 3 } })
    assert_equal [1, 2, 3], ints.sort
  end

  def test_numeric_bounds_multiple_of_and_draft04_exclusives
    assert_equal 10, @synth.synthesize({ "type" => "integer", "minimum" => 10, "exclusiveMinimum" => 5,
                                         "maximum" => 10 })
    assert_equal 6, @synth.synthesize({ "type" => "integer", "exclusiveMinimum" => 5, "exclusiveMaximum" => 6 })
    assert_equal 6, @synth.synthesize({ "type" => "integer", "minimum" => 5, "maximum" => 6,
                                        "exclusiveMinimum" => true })
    assert_equal(-3, @synth.synthesize({ "type" => "integer", "minimum" => -5, "maximum" => -1, "multipleOf" => 3 }))

    (1..10).each do |seed|
      val = @synth.synthesize({ "type" => "integer", "minimum" => 1, "maximum" => 10, "multipleOf" => 1.5 }, seed: seed)
      assert_equal 0, val % 3
    end

    tiny = @synth.synthesize({ "type" => "number", "exclusiveMinimum" => 0.0, "exclusiveMaximum" => 0.005 })
    assert_operator tiny, :>, 0.0
    assert_operator tiny, :<, 0.005

    sub_micro = @synth.synthesize({ "type" => "number", "exclusiveMinimum" => 0.0, "maximum" => 1e-8 })
    assert_operator sub_micro, :>, 0.0
    assert_operator sub_micro, :<=, 1e-8

    exact = @synth.synthesize({ "type" => "number", "minimum" => 0.125, "maximum" => 0.125, "multipleOf" => 0.125 })
    assert_in_delta 0.125, exact, 0.0001

    frac_uniq = @synth.synthesize({ "type" => "array", "minItems" => 3, "uniqueItems" => true,
                                    "items" => { "type" => "integer", "minimum" => 0, "maximum" => 9,
                                                 "multipleOf" => 1.5 } })
    assert(frac_uniq.all? { |n| (n % 3).zero? })

    enum_nil = @synth.synthesize({ "type" => "array", "minItems" => 2, "uniqueItems" => true,
                                   "items" => { "enum" => ["a", nil] } })
    assert_equal 2, enum_nil.uniq.size
    assert_includes enum_nil, nil
  end

  def test_extra_formats_object_hints_hash_order_and_examples
    s_ab = { "type" => "object", "properties" => { "a" => { "type" => "string" }, "b" => { "type" => "string" } } }
    s_ba = { "type" => "object", "properties" => { "b" => { "type" => "string" }, "a" => { "type" => "string" } } }
    assert_equal @synth.synthesize(s_ab), @synth.synthesize(s_ba)

    formats = @synth.synthesize({
                                  "type" => "object",
                                  "properties" => {
                                    "t" => { "type" => "string", "format" => "time" },
                                    "ip6" => { "type" => "string", "format" => "ipv6" },
                                    "dur" => { "type" => "string", "format" => "duration" },
                                    "b64" => { "type" => "string", "format" => "byte" }
                                  }
                                })
    assert_match(/\A\d{2}:\d{2}:00Z\z/, formats["t"])
    assert_match(/\A2001:db8::[0-9a-f]+\z/, formats["ip6"])
    assert_match(/\AP\d+D\z/, formats["dur"])
    refute_empty formats["b64"]

    req_only = @synth.synthesize({ "required" => ["id"], "minProperties" => 2 })
    assert_equal 2, req_only.size
    assert req_only.key?("id")

    pref = Cuecard::SchemaSynthesizer.new(seed: 1, prefer_examples: true)
    assert_equal "demo", pref.synthesize({ "type" => "string", "examples" => ["demo"] })
    assert_equal "fallback", pref.synthesize({ "type" => "string", "default" => "fallback" })
  end
end
