# frozen_string_literal: true

module Cuecard
  class SchemaSynthesizer
    module RefMerger
      MIN_BOUND_KEYS = %w[minimum exclusiveMinimum minLength minItems minProperties].freeze
      MAX_BOUND_KEYS = %w[maximum exclusiveMaximum maxLength maxItems maxProperties].freeze

      module_function

      def non_empty_array?(value)
        value.is_a?(Array) && !value.empty?
      end

      def merge_all_of(branches, root, active_refs)
        branches.each_with_object({}) do |branch, acc|
          next unless branch.is_a?(Hash)

          merge_into!(acc, expand_all_of_branch(branch, root, active_refs))
        end
      end

      def expand_all_of_branch(branch, root, active_refs)
        if branch.key?("$ref")
          ref = branch["$ref"].to_s
          return {} if active_refs.include?(ref)

          resolved = resolve_ref(ref, root)
          return {} unless resolved.is_a?(Hash)

          target = expand_all_of_branch(resolved, root, active_refs | Set[ref])
          siblings = branch.except("$ref")
          expanded_siblings = siblings.empty? ? {} : expand_all_of_branch(siblings, root, active_refs)
          return merge_schemas(target, expanded_siblings)
        end

        return branch unless non_empty_array?(branch["allOf"])

        nested = merge_all_of(branch["allOf"], root, active_refs)
        merge_schemas(nested, branch.except("allOf"))
      end

      def merge_schemas(left, right)
        merge_into!(left.dup, right)
      end

      def merge_into!(target, source)
        source.each do |key, val|
          target[key] = target.key?(key) ? merge_pair(key, target[key], val) : val
        end
        target
      end

      def merge_pair(key, left, right)
        return merge_schemas(left, right) if left.is_a?(Hash) && right.is_a?(Hash)
        return merge_types(left, right) if key == "type"
        return merge_numeric_bound(key, left, right) if bound_pair?(key, left, right)
        return merge_arrays(key, left, right) if left.is_a?(Array) && right.is_a?(Array)

        right
      end

      def bound_pair?(key, left, right)
        (MIN_BOUND_KEYS.include?(key) || MAX_BOUND_KEYS.include?(key)) &&
          left.is_a?(Numeric) && right.is_a?(Numeric)
      end

      def merge_numeric_bound(key, left, right)
        MIN_BOUND_KEYS.include?(key) ? [left, right].max : [left, right].min
      end

      def merge_arrays(key, left, right)
        key == "enum" ? left & right : (left + right).uniq
      end

      def merge_types(left, right)
        intersection = normalize_type_list(left) & normalize_type_list(right)
        return intersection.first if intersection.size == 1
        return intersection unless intersection.empty?

        right
      end

      def normalize_type_list(raw)
        Array(raw).map { |t| t.to_s.downcase }
      end

      def resolve_ref(ref, root)
        return root if ref == "#"
        return nil unless ref.start_with?("#/")

        segments = ref.delete_prefix("#/").split("/", -1).map { |seg| unescape_pointer(seg) }
        segments.reduce(root) do |current, seg|
          if current.is_a?(Hash) && current.key?(seg)
            current[seg]
          elsif current.is_a?(Array) && seg.match?(/\A(?:0|[1-9]\d*)\z/) && seg.to_i < current.length
            current[seg.to_i]
          else
            break nil
          end
        end
      end

      def unescape_pointer(seg)
        decoded = seg.gsub(/%([0-9A-Fa-f]{2})/) { [Regexp.last_match(1).to_i(16)].pack("C") }
        decoded.force_encoding(Encoding::UTF_8) if decoded.dup.force_encoding(Encoding::UTF_8).valid_encoding?
        decoded.gsub("~1", "/").gsub("~0", "~")
      end

      def pick_branch(branches, root, visited_refs)
        non_null = branches.find do |branch|
          next false unless branch.is_a?(Hash)

          resolved = follow_branch_ref(branch, root, visited_refs)
          resolved && !null_branch?(resolved)
        end
        non_null || branches.first
      end

      def follow_branch_ref(branch, root, visited_refs)
        seen = visited_refs.dup
        current = branch
        while current.is_a?(Hash) && current.key?("$ref")
          ref = current["$ref"].to_s
          return nil if seen.include?(ref)

          seen.add(ref)
          current = resolve_ref(ref, root)
        end
        current.is_a?(Hash) ? current : nil
      end

      def null_branch?(schema)
        return true if schema["type"].to_s.downcase == "null"
        return true if schema["type"].is_a?(Array) && normalize_type_list(schema["type"]) == ["null"]

        schema.key?("const") && schema["const"].nil?
      end
    end
  end
end
