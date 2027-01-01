# frozen_string_literal: true

require "base64"
require "digest"
require "time"
require_relative "schema_synthesizer/merger"
require_relative "schema_synthesizer/numeric"

module Cuecard
  class SchemaSynthesizer
    SAMPLE_WORDS = %w[
      alpha bravo delta echo focus guide harbor index
      jargon kernel ledger matrix notion orbit pulse query
      relay signal token unity vector widget xylem yield
    ].freeze

    NO_EXAMPLE = Object.new.freeze
    MAX_SYNTH_ITEMS = 1_000
    MAX_SYNTH_STRING_LENGTH = 10_000
    OBJECT_HINT_KEYS = %w[properties required additionalProperties patternProperties minProperties].freeze
    ARRAY_HINT_KEYS = %w[prefixItems minItems maxItems uniqueItems].freeze
    STATIC_FORMATS = {
      "regex" => "^[a-z]+$"
    }.freeze
    DYNAMIC_FORMATS = {
      "email" => ->(rng) { "user-#{rng.rand(100..999)}@example.com" },
      "uri" => ->(rng) { "https://example.com/items/#{rng.rand(100..999)}" },
      "url" => ->(rng) { "https://example.com/items/#{rng.rand(100..999)}" },
      "iri" => ->(rng) { "https://example.com/items/#{rng.rand(100..999)}" },
      "uri-reference" => ->(rng) { "/items/#{rng.rand(100..999)}" },
      "date" => ->(rng) { format("2026-%02d-%02d", rng.rand(1..12), rng.rand(1..28)) },
      "time" => ->(rng) { format("%02d:%02d:00Z", rng.rand(0..23), rng.rand(0..59)) },
      "date-time" => lambda { |rng|
        format("2026-%02d-%02dT%02d:00:00Z", rng.rand(1..12), rng.rand(1..28), rng.rand(0..23))
      },
      "duration" => ->(rng) { "P#{rng.rand(1..14)}D" },
      "uuid" => ->(rng) { SchemaSynthesizer.format_uuid(rng) },
      "ipv4" => ->(rng) { "192.0.2.#{rng.rand(1..254)}" },
      "ipv6" => ->(rng) { "2001:db8::#{rng.rand(1..254).to_s(16)}" },
      "hostname" => ->(rng) { "service-#{rng.rand(1..99)}.example.com" },
      "json-pointer" => ->(rng) { "/items/#{rng.rand(0..9)}" },
      "byte" => ->(rng) { Base64.strict_encode64("sample-#{rng.rand(10..99)}") }
    }.freeze

    def self.format_uuid(rng)
      bytes = Array.new(16) { rng.rand(0..255) }
      bytes[6] = (bytes[6] & 0x0f) | 0x40
      bytes[8] = (bytes[8] & 0x3f) | 0x80
      hex = bytes.map { |b| format("%02x", b) }.join
      "#{hex[0, 8]}-#{hex[8, 4]}-#{hex[12, 4]}-#{hex[16, 4]}-#{hex[20, 12]}"
    end

    def initialize(seed: 42, prefer_examples: false)
      @seed = seed
      @prefer_examples = prefer_examples
    end

    def synthesize(schema, seed: @seed)
      return nil unless schema.is_a?(Hash)

      normalized = deep_stringify_keys(schema)
      rng = Random.new(normalize_seed(seed))
      generate(normalized, normalized, rng, Set.new)
    end

    private

    def normalize_seed(seed)
      case seed
      when Integer then seed
      when nil then Random.new_seed
      else Digest::SHA256.hexdigest(seed.to_s)[0, 16].to_i(16)
      end
    end

    def deep_stringify_keys(value, seen = {}.compare_by_identity)
      return nil if (value.is_a?(Hash) || value.is_a?(Array)) && seen.key?(value)

      case value
      when Hash
        seen[value] = true
        result = value.each_with_object({}) { |(k, v), out| out[k.to_s] = deep_stringify_keys(v, seen) }
        seen.delete(value)
        result
      when Array
        seen[value] = true
        result = value.map { |item| deep_stringify_keys(item, seen) }
        seen.delete(value)
        result
      else
        value
      end
    end

    def generate(node, root, rng, visited_refs)
      return nil unless node.is_a?(Hash)
      return generate_ref(node, root, rng, visited_refs) if node.key?("$ref")
      return deep_dup(node["const"]) if node.key?("const")
      return deep_dup(node["enum"][rng.rand(node["enum"].size)]) if RefMerger.non_empty_array?(node["enum"])

      example = pick_example(node)
      return deep_dup(example) unless example.equal?(NO_EXAMPLE)

      return generate_all_of(node, root, rng, visited_refs) if RefMerger.non_empty_array?(node["allOf"])

      branches = pick_combinator_branches(node)
      return generate_branch(node, branches, root, rng, visited_refs) if branches

      dispatch_type(node, root, rng, visited_refs)
    end

    def pick_combinator_branches(node)
      return node["anyOf"] if RefMerger.non_empty_array?(node["anyOf"])
      return node["oneOf"] if RefMerger.non_empty_array?(node["oneOf"])

      nil
    end

    def deep_dup(value)
      case value
      when Hash then value.transform_values { |v| deep_dup(v) }
      when Array then value.map { |item| deep_dup(item) }
      else value
      end
    end

    def pick_example(node)
      return NO_EXAMPLE unless @prefer_examples
      return node["examples"].first if RefMerger.non_empty_array?(node["examples"])
      return node["default"] if node.key?("default")

      NO_EXAMPLE
    end

    def generate_ref(node, root, rng, visited_refs)
      ref = node["$ref"].to_s
      return nil if visited_refs.include?(ref)

      resolved = RefMerger.resolve_ref(ref, root)
      return nil unless resolved.is_a?(Hash)

      siblings = node.except("$ref")
      target = siblings.empty? ? resolved : RefMerger.merge_schemas(resolved, siblings)
      generate(target, root, rng, visited_refs | Set[ref])
    end

    def generate_all_of(node, root, rng, visited_refs)
      merged = RefMerger.merge_all_of(node["allOf"], root, visited_refs.dup)
      generate(RefMerger.merge_schemas(merged, node.except("allOf")), root, rng, visited_refs)
    end

    def generate_branch(node, branches, root, rng, visited_refs)
      chosen = RefMerger.pick_branch(branches, root, visited_refs)
      return nil unless chosen.is_a?(Hash)

      siblings = node.except("anyOf", "oneOf")
      target, next_refs = merge_branch_target(chosen, siblings, root, visited_refs)
      return nil unless target

      generate(target, root, rng, next_refs)
    end

    def merge_branch_target(chosen, siblings, root, visited_refs)
      return [chosen, visited_refs] if siblings.empty?
      return [RefMerger.merge_schemas(siblings, chosen), visited_refs] unless chosen.key?("$ref")

      ref = chosen["$ref"].to_s
      resolved = RefMerger.resolve_ref(ref, root)
      return [nil, visited_refs] unless resolved.is_a?(Hash) && !visited_refs.include?(ref)

      [RefMerger.merge_schemas(siblings, RefMerger.merge_schemas(resolved, chosen.except("$ref"))),
       visited_refs | Set[ref]]
    end

    def dispatch_type(node, root, rng, visited_refs)
      case effective_type(node)
      when "object" then generate_object(node, root, rng, visited_refs)
      when "array" then generate_array(node, root, rng, visited_refs)
      when "string" then generate_string(node, rng)
      when "integer" then NumericHelpers.generate_integer(node, rng)
      when "number" then NumericHelpers.generate_number(node, rng)
      when "boolean" then rng.rand(2).zero?
      when "null" then nil
      else "sample"
      end
    end

    def effective_type(node)
      raw = node["type"]
      if raw.is_a?(Array)
        non_null = raw.map { |t| t.to_s.downcase }.reject { |t| t == "null" }
        return non_null.first || "null"
      end

      return raw.to_s.downcase if raw.is_a?(String)
      return "object" if OBJECT_HINT_KEYS.any? { |k| node.key?(k) }
      return "array" if ARRAY_HINT_KEYS.any? { |k| node.key?(k) } || node.key?("items")
      return "null" if node["nullable"] == true

      "string"
    end

    def generate_object(node, root, rng, visited_refs)
      props = node["properties"].is_a?(Hash) ? node["properties"] : {}
      out = {}
      props.keys.sort.each { |key| out[key] = generate(props[key], root, rng, visited_refs) }

      extra = node["additionalProperties"].is_a?(Hash) ? node["additionalProperties"] : { "type" => "string" }
      Array(node["required"]).map(&:to_s).sort.each do |req_key|
        out[req_key] = generate(extra, root, rng, visited_refs) unless out.key?(req_key)
      end

      fill_min_properties!(out, node, extra, root, rng, visited_refs)
      out
    end

    def fill_min_properties!(out, node, extra_schema, root, rng, visited_refs)
      return if node["additionalProperties"] == false
      return unless node["minProperties"].is_a?(Numeric)

      target = [node["minProperties"].to_i, MAX_SYNTH_ITEMS].min
      idx = 0
      while out.size < target
        key = "field_#{idx}"
        idx += 1
        out[key] = generate(extra_schema, root, rng, visited_refs) unless out.key?(key)
      end
    end

    def generate_array(node, root, rng, visited_refs)
      min_items = clamp_non_negative_int(node["minItems"], MAX_SYNTH_ITEMS)
      max_items = node.key?("maxItems") ? clamp_non_negative_int(node["maxItems"], MAX_SYNTH_ITEMS) : nil
      return [] if max_items&.zero?

      prefix = resolve_prefix_items(node)
      items = prefix.map { |schema| generate(schema, root, rng, visited_refs) }
      items = items.first(max_items) if max_items && items.size > max_items

      tail_schema = node["items"]
      unless tail_schema == false
        resolved_tail = tail_schema.is_a?(Hash) ? tail_schema : { "type" => "string" }
        target = array_target_count(min_items, max_items, items.size)
        items << generate(resolved_tail, root, rng, visited_refs) while items.size < target
        ensure_unique_items(items, resolved_tail, root, rng, visited_refs) if node["uniqueItems"]
      end
      items
    end

    def resolve_prefix_items(node)
      return node["prefixItems"] if node["prefixItems"].is_a?(Array)
      return node["items"] if node["items"].is_a?(Array)

      []
    end

    def array_target_count(min_items, max_items, prefix_size)
      return [min_items, max_items].compact.min if min_items.positive?
      return prefix_size if prefix_size.positive?

      max_items ? [1, max_items].min : 1
    end

    def clamp_non_negative_int(value, ceiling)
      value.is_a?(Numeric) ? value.to_i.clamp(0, ceiling) : 0
    end

    def ensure_unique_items(items, item_schema, root, rng, visited_refs)
      seen = {}
      items.each_with_index do |val, idx|
        candidate = val
        key = canonical_key(candidate)
        attempts = 0
        while seen.key?(key) && attempts < 32
          candidate = unique_variant(item_schema, root, rng, visited_refs, seen, idx + attempts + 1)
          key = canonical_key(candidate)
          attempts += 1
        end
        items[idx] = candidate
        seen[key] = true
      end
    end

    def canonical_key(value)
      return [:num, value.to_r] if value.is_a?(Integer) || (value.is_a?(Float) && value.finite?)

      [:val, value]
    end

    def unique_variant(item_schema, root, rng, visited_refs, seen, step)
      if RefMerger.non_empty_array?(item_schema["enum"])
        unused_idx = item_schema["enum"].index { |val| !seen.key?(canonical_key(val)) }
        return deep_dup(item_schema["enum"][unused_idx]) unless unused_idx.nil?
      end

      key_fn = method(:canonical_key)
      case effective_type(item_schema)
      when "string" then unique_string_variant(item_schema, rng, step)
      when "integer" then NumericHelpers.unique_integer_variant(item_schema, rng, seen, key_fn)
      when "number" then NumericHelpers.unique_number_variant(item_schema, rng, seen, key_fn)
      else generate(item_schema, root, rng, visited_refs)
      end
    end

    def unique_string_variant(schema, rng, step)
      return generate_string(schema, rng) if schema["format"]

      suffix = "-#{step}"
      max_len = schema["maxLength"].is_a?(Numeric) ? [schema["maxLength"].to_i, 0].max : nil
      base = generate_string(schema, rng)
      return base[0, max_len] if max_len && max_len <= suffix.length

      candidate = "#{base}#{suffix}"
      max_len && candidate.length > max_len ? "#{base[0, max_len - suffix.length]}#{suffix}" : candidate
    end

    def generate_string(node, rng)
      result = (generate_format(node["format"], rng) || SAMPLE_WORDS[rng.rand(SAMPLE_WORDS.size)]).dup
      min_len = string_bound(node["minLength"])
      max_len = string_bound(node["maxLength"])

      if min_len && result.length < min_len
        result << "sample " until result.length >= min_len
        result = result.strip
        result << ("x" * (min_len - result.length)) if result.length < min_len
      end
      max_len && result.length > max_len ? result[0, max_len] : result
    end

    def string_bound(value)
      value.is_a?(Numeric) ? clamp_non_negative_int(value, MAX_SYNTH_STRING_LENGTH) : nil
    end

    def generate_format(format, rng)
      key = format.to_s.downcase
      return STATIC_FORMATS[key] if STATIC_FORMATS.key?(key)

      DYNAMIC_FORMATS[key]&.call(rng)
    end
  end
end
