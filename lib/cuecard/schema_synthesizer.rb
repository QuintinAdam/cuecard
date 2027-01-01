# frozen_string_literal: true

require "digest"
require "time"

module Cuecard
  class SchemaSynthesizer
    SAMPLE_WORDS = %w[
      alpha bravo delta echo focus guide harbor index
      jargon kernel ledger matrix notion orbit pulse query
      relay signal token unity vector widget xylem yield
    ].freeze

    NO_EXAMPLE = Object.new.freeze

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

    def deep_stringify_keys(value)
      case value
      when Hash
        value.each_with_object({}) { |(k, v), out| out[k.to_s] = deep_stringify_keys(v) }
      when Array
        value.map { |item| deep_stringify_keys(item) }
      else
        value
      end
    end

    def generate(node, root, rng, visited_refs)
      return nil unless node.is_a?(Hash)
      return generate_ref(node["$ref"].to_s, root, rng, visited_refs) if node.key?("$ref")
      return node["const"] if node.key?("const")
      return pick_enum(node["enum"], rng) if non_empty_array?(node["enum"])

      example = pick_example(node)
      return example unless example.equal?(NO_EXAMPLE)

      return generate_all_of(node, root, rng, visited_refs) if non_empty_array?(node["allOf"])

      branches = node["anyOf"] || node["oneOf"]
      return generate(pick_branch(branches, root), root, rng, visited_refs) if non_empty_array?(branches)

      dispatch_type(node, root, rng, visited_refs)
    end

    def non_empty_array?(value)
      value.is_a?(Array) && !value.empty?
    end

    def pick_example(node)
      return NO_EXAMPLE unless @prefer_examples
      return node["examples"].first if non_empty_array?(node["examples"])
      return node["default"] if node.key?("default")

      NO_EXAMPLE
    end

    def generate_ref(ref, root, rng, visited_refs)
      return nil if visited_refs.include?(ref)

      resolved = resolve_ref(ref, root)
      return nil unless resolved

      generate(resolved, root, rng, visited_refs | Set[ref])
    end

    def generate_all_of(node, root, rng, visited_refs)
      merged = merge_all_of(node["allOf"], root, visited_refs)
      rest = node.except("allOf")
      generate(merged.merge(rest) { |_k, a, b| merge_pair(a, b) }, root, rng, visited_refs)
    end

    def dispatch_type(node, root, rng, visited_refs)
      type = effective_type(node)
      case type
      when "object" then generate_object(node, root, rng, visited_refs)
      when "array" then generate_array(node, root, rng, visited_refs)
      when "string" then generate_string(node, rng)
      when "integer" then generate_integer(node, rng)
      when "number" then generate_number(node, rng)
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
      return "object" if node["properties"].is_a?(Hash)
      return "array" if node["items"].is_a?(Hash) || node["prefixItems"].is_a?(Array)
      return "null" if node["nullable"] == true

      "string"
    end

    def generate_object(node, root, rng, visited_refs)
      props = node["properties"]
      return {} unless props.is_a?(Hash)

      props.each_with_object({}) do |(key, child), out|
        out[key] = generate(child, root, rng, visited_refs)
      end
    end

    def generate_array(node, root, rng, visited_refs)
      prefix = node["prefixItems"]
      if prefix.is_a?(Array) && !prefix.empty?
        return prefix.map { |item_schema| generate(item_schema, root, rng, visited_refs) }
      end

      item_schema = node["items"].is_a?(Hash) ? node["items"] : { "type" => "string" }
      min_items = [node["minItems"].to_i, 0].max
      max_items = node.key?("maxItems") ? node["maxItems"].to_i : nil
      count = if max_items&.zero?
                0
              elsif min_items.positive?
                min_items
              elsif max_items
                [1, max_items].min
              else
                1
              end

      return [] if count.zero?

      items = Array.new(count) { generate(item_schema, root, rng, visited_refs) }
      ensure_unique_items(items, item_schema, root, rng, visited_refs) if node["uniqueItems"]
      items
    end

    def ensure_unique_items(items, item_schema, root, rng, visited_refs)
      seen = {}
      items.each_with_index do |val, idx|
        candidate = val
        attempts = 0
        while seen.key?(candidate) && attempts < 16
          candidate = unique_variant(item_schema, root, rng, visited_refs, idx + attempts + 1)
          attempts += 1
        end
        items[idx] = candidate
        seen[candidate] = true
      end
    end

    def unique_variant(item_schema, root, rng, visited_refs, step)
      type = effective_type(item_schema)
      case type
      when "string" then "#{generate_string(item_schema, rng)}-#{step}"
      when "integer" then generate_integer(item_schema, rng) + step
      when "number" then (generate_number(item_schema, rng) + step).round(2)
      else generate(item_schema, root, rng, visited_refs)
      end
    end

    def generate_string(node, rng)
      formatted = generate_format(node["format"], rng)
      base = formatted || SAMPLE_WORDS[rng.rand(SAMPLE_WORDS.size)]

      min_len = node["minLength"].is_a?(Numeric) ? node["minLength"].to_i : nil
      max_len = node["maxLength"].is_a?(Numeric) ? node["maxLength"].to_i : nil

      result = base.dup
      if min_len && result.length < min_len
        pad_word = "sample "
        result << pad_word until result.length >= min_len
        result = result.strip
        result << ("x" * (min_len - result.length)) if result.length < min_len
      end
      result = result[0, max_len] if max_len && max_len >= 0 && result.length > max_len
      result
    end

    def generate_format(format, rng)
      case format.to_s.downcase
      when "email" then "user-#{rng.rand(100..999)}@example.com"
      when "uri", "url" then "https://example.com/items/#{rng.rand(100..999)}"
      when "date" then format("2026-%02d-%02d", rng.rand(1..12), rng.rand(1..28))
      when "date-time" then format("2026-%02d-%02dT%02d:00:00Z", rng.rand(1..12), rng.rand(1..28), rng.rand(0..23))
      when "uuid" then format_uuid(rng)
      when "ipv4" then "192.0.2.#{rng.rand(1..254)}"
      when "hostname" then "service-#{rng.rand(1..99)}.example.com"
      end
    end

    def format_uuid(rng)
      bytes = Array.new(16) { rng.rand(0..255) }
      bytes[6] = (bytes[6] & 0x0f) | 0x40
      bytes[8] = (bytes[8] & 0x3f) | 0x80
      hex = bytes.map { |b| format("%02x", b) }.join
      "#{hex[0, 8]}-#{hex[8, 4]}-#{hex[12, 4]}-#{hex[16, 4]}-#{hex[20, 12]}"
    end

    def generate_integer(node, rng)
      low = integer_lower_bound(node)
      high = integer_upper_bound(node, low)
      val = low == high ? low : rng.rand(low..high)

      if node["multipleOf"].is_a?(Numeric) && node["multipleOf"].positive?
        step = node["multipleOf"].to_i
        step = 1 if step.zero?
        val = ((val.to_f / step).ceil * step)
        val = low if val < low
        val = ((high.to_f / step).floor * step) if val > high && high >= step
      end
      val
    end

    def integer_lower_bound(node)
      if node["exclusiveMinimum"].is_a?(Numeric)
        node["exclusiveMinimum"].floor + 1
      elsif node["minimum"].is_a?(Numeric)
        node["minimum"].ceil
      else
        0
      end
    end

    def integer_upper_bound(node, low)
      if node["exclusiveMaximum"].is_a?(Numeric)
        node["exclusiveMaximum"].ceil - 1
      elsif node["maximum"].is_a?(Numeric)
        node["maximum"].floor
      else
        [low, 100].max
      end
    end

    def generate_number(node, rng)
      low = if node["exclusiveMinimum"].is_a?(Numeric)
              node["exclusiveMinimum"].to_f + 0.01
            elsif node["minimum"].is_a?(Numeric)
              node["minimum"].to_f
            else
              0.0
            end

      high = if node["exclusiveMaximum"].is_a?(Numeric)
               node["exclusiveMaximum"].to_f - 0.01
             elsif node["maximum"].is_a?(Numeric)
               node["maximum"].to_f
             else
               [low, 100.0].max
             end

      val = high <= low ? low : (low + (rng.rand * (high - low)))
      if node["multipleOf"].is_a?(Numeric) && node["multipleOf"].positive?
        step = node["multipleOf"].to_f
        val = (val / step).round * step
      end
      val.round(2)
    end

    def pick_enum(values, rng)
      values[rng.rand(values.size)]
    end

    def pick_branch(branches, root)
      non_null = branches.find do |branch|
        resolved = branch.is_a?(Hash) && branch["$ref"] ? resolve_ref(branch["$ref"], root) : branch
        resolved.is_a?(Hash) && resolved["type"].to_s.downcase != "null"
      end
      non_null || branches.first
    end

    def merge_all_of(branches, root, visited_refs)
      branches.each_with_object({}) do |branch, acc|
        resolved = if branch.is_a?(Hash) && branch["$ref"] && !visited_refs.include?(branch["$ref"].to_s)
                     resolve_ref(branch["$ref"].to_s, root) || {}
                   else
                     branch.is_a?(Hash) ? branch : {}
                   end
        acc.merge!(resolved) { |_key, a, b| merge_pair(a, b) }
      end
    end

    def merge_pair(left, right)
      if left.is_a?(Hash) && right.is_a?(Hash)
        left.merge(right) { |_k, a, b| merge_pair(a, b) }
      elsif left.is_a?(Array) && right.is_a?(Array)
        (left + right).uniq
      else
        right
      end
    end

    def resolve_ref(ref, root)
      return nil unless ref.start_with?("#/")

      segments = ref.delete_prefix("#/").split("/").map { |seg| seg.gsub("~1", "/").gsub("~0", "~") }
      segments.reduce(root) do |current, seg|
        break nil unless current.is_a?(Hash) && current.key?(seg)

        current[seg]
      end
    end
  end
end
