# frozen_string_literal: true

module Cuecard
  class SchemaSynthesizer
    module NumericHelpers
      module_function

      def generate_integer(node, rng)
        low, high = integer_bounds(node)
        step = multiple_of_rational(node)
        return pick_integer_multiple(low, high, step, rng) if step
        return low if high <= low

        rng.rand(low..high)
      end

      def pick_integer_multiple(low, high, step, rng)
        # In reduced form p/q, integers divisible by p/q are exact multiples of p.
        int_step = step.numerator
        first_mult = align_up(low, int_step).to_i
        last_mult = align_down(high, int_step).to_i
        return first_mult if last_mult < first_mult

        slots = (last_mult - first_mult) / int_step
        first_mult + (rng.rand(0..slots) * int_step)
      end

      def integer_bounds(node)
        low = integer_low_bound(node)
        high = integer_high_bound(node, low)
        [low, high]
      end

      def integer_low_bound(node)
        min_val = node["minimum"]
        excl_min = node["exclusiveMinimum"]
        candidates = []
        candidates << (excl_min.floor + 1) if excl_min.is_a?(Numeric)
        candidates << (min_val.floor + 1) if excl_min == true && min_val.is_a?(Numeric)
        candidates << min_val.ceil if min_val.is_a?(Numeric) && excl_min != true
        candidates.empty? ? 0 : candidates.max
      end

      def integer_high_bound(node, low)
        max_val = node["maximum"]
        excl_max = node["exclusiveMaximum"]
        candidates = []
        candidates << (excl_max.ceil - 1) if excl_max.is_a?(Numeric)
        candidates << (max_val.ceil - 1) if excl_max == true && max_val.is_a?(Numeric)
        candidates << max_val.floor if max_val.is_a?(Numeric) && excl_max != true
        candidates.empty? ? [low, 100].max : candidates.min
      end

      def generate_number(node, rng)
        low, high = number_bounds(node)
        step = multiple_of_rational(node)
        return pick_number_multiple(low, high, step, rng) if step
        return low.round(bound_precision(low, high)) if high <= low

        val = low + (rng.rand * (high - low))
        val.round(bound_precision(low, high)).clamp(low, high)
      end

      def pick_number_multiple(low, high, step, rng)
        first_mult = align_up(low, step)
        last_mult = align_down(high, step)
        return format_rational(first_mult, step) if last_mult < first_mult

        slots = ((last_mult - first_mult) / step).to_i
        format_rational(first_mult + (rng.rand(0..slots) * step), step)
      end

      def number_bounds(node)
        min_val = numeric_float(node["minimum"])
        max_val = numeric_float(node["maximum"])
        excl_min = extract_exclusive_bound(node, "exclusiveMinimum", min_val)
        excl_max = extract_exclusive_bound(node, "exclusiveMaximum", max_val)

        base_low = [min_val, excl_min].compact.max || 0.0
        base_high = [max_val, excl_max].compact.min || [base_low, 100.0].max
        eps = compute_epsilon(base_low, base_high)

        low = combine_number_low(min_val, excl_min, node["exclusiveMinimum"], eps)
        high = combine_number_high(max_val, excl_max, node["exclusiveMaximum"], eps, low)
        [low, high]
      end

      def combine_number_low(min_val, excl_min, raw_excl, eps)
        candidates = []
        candidates << min_val if min_val && raw_excl != true
        candidates << (excl_min + eps) if excl_min
        candidates.empty? ? 0.0 : candidates.max
      end

      def combine_number_high(max_val, excl_max, raw_excl, eps, low)
        candidates = []
        candidates << max_val if max_val && raw_excl != true
        candidates << (excl_max - eps) if excl_max
        candidates.empty? ? [low, 100.0].max : candidates.min
      end

      def numeric_float(value)
        value.is_a?(Numeric) ? value.to_f : nil
      end

      def extract_exclusive_bound(node, excl_key, inclusive_val)
        return node[excl_key].to_f if node[excl_key].is_a?(Numeric)
        return inclusive_val if node[excl_key] == true && inclusive_val

        nil
      end

      def compute_epsilon(low, high)
        span = (high - low).abs
        return 0.01 if span.zero? || span >= 1.0

        [span * 0.1, 1e-6].min
      end

      def bound_precision(low, high)
        span = (high - low).abs
        return 2 if span.zero? || span >= 1.0

        [-Math.log10(span).floor + 2, 10].min
      end

      def multiple_of_rational(node)
        raw = node["multipleOf"]
        return nil unless raw.is_a?(Numeric) && raw.positive?

        Rational(raw.to_s)
      rescue ArgumentError
        nil
      end

      def align_up(value, step)
        (value.to_r / step).ceil * step
      end

      def align_down(value, step)
        (value.to_r / step).floor * step
      end

      def format_rational(value, step)
        return value.to_i if value.denominator == 1

        step_str = format("%.10f", step.to_f).sub(/0+\z/, "")
        decimals = [step_str.split(".").last.to_s.length, 2].max
        value.to_f.round(decimals.clamp(2, 10))
      end

      def unique_integer_variant(schema, rng, seen, key_fn)
        low, high = integer_bounds(schema)
        step = multiple_of_rational(schema)
        inc = step ? step.numerator : 1
        candidate = align_up(low, inc)
        limit = align_down(high, inc)
        while candidate <= limit
          int_val = candidate.to_i
          return int_val unless seen.key?(key_fn.call(int_val))

          candidate += inc
        end
        generate_integer(schema, rng)
      end

      def unique_number_variant(schema, rng, seen, key_fn)
        low, high = number_bounds(schema)
        step = multiple_of_rational(schema)
        if step
          candidate = align_up(low, step)
          limit = align_down(high, step)
          while candidate <= limit
            val = format_rational(candidate, step)
            return val unless seen.key?(key_fn.call(val))

            candidate += step
          end
        end
        generate_number(schema, rng)
      end
    end
  end
end
