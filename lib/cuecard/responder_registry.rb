# frozen_string_literal: true

require "monitor"

module Cuecard
  class ResponderRegistry
    Entry = Struct.new(
      :matcher,
      :handler,
      :remaining,
      :scoped,
      :kind,
      keyword_init: true
    ) do
      def matches?(request)
        matcher.call(request)
      end

      def consume!
        return if remaining.nil?

        self.remaining -= 1
      end

      def exhausted?
        !remaining.nil? && remaining <= 0
      end
    end

    def initialize
      @monitor = Monitor.new
      @entries = []
    end

    def on(provider: nil, model: nil, prompt: nil, tool: nil, schema: nil,
           path: nil, after_result: false, once: false, times: nil, scoped: false, &block)
      raise ArgumentError, "Cuecard responder requires a block" unless block

      remaining = normalize_remaining(once: once, times: times)
      kind = tool ? :tool : :generic
      matcher = build_matcher(
        provider: provider,
        model: model,
        prompt: prompt,
        tool: tool,
        schema: schema,
        path: path,
        after_result: after_result
      )

      register_entry(Entry.new(matcher: matcher, handler: block, remaining: remaining, scoped: scoped, kind: kind))
    end

    def on_schema(properties: nil, name: nil, path: nil, once: false, times: nil, scoped: false, &)
      on(schema: { properties: properties, name: name }, path: path, once: once, times: times, scoped: scoped, &)
    end

    def on_tool(tool_name, after_result: false, once: false, times: nil, scoped: false, &)
      on(tool: tool_name.to_s, after_result: after_result, once: once, times: times, scoped: scoped, &)
    end

    def on_prompt(matcher, once: false, times: nil, scoped: false, &)
      on(prompt: matcher, once: once, times: times, scoped: scoped, &)
    end

    def on_model(matcher, once: false, times: nil, scoped: false, &)
      on(model: matcher, once: once, times: times, scoped: scoped, &)
    end

    def on_provider(provider, once: false, times: nil, scoped: false, &)
      on(provider: provider, once: once, times: times, scoped: scoped, &)
    end

    def on_request(predicate = nil, once: false, times: nil, scoped: false, &block)
      raise ArgumentError, "Cuecard responder requires a block" unless block

      pred = predicate || ->(_req) { true }
      remaining = normalize_remaining(once: once, times: times)
      register_entry(Entry.new(matcher: pred, handler: block, remaining: remaining, scoped: scoped, kind: :generic))
    end

    def match(request)
      snapshot = @monitor.synchronize { @entries.dup }
      snapshot.each do |candidate|
        next unless candidate.matches?(request)

        claimed = @monitor.synchronize do
          next false unless @entries.include?(candidate) && !candidate.exhausted?

          candidate.consume!
          @entries.delete(candidate) if candidate.exhausted?
          true
        end
        return candidate if claimed
      end
      nil
    end

    def clear!
      @monitor.synchronize { @entries.clear }
    end

    def reset_scoped!
      @monitor.synchronize { @entries.reject!(&:scoped) }
    end

    def size
      @monitor.synchronize { @entries.size }
    end

    private

    def normalize_remaining(once:, times:)
      return 1 if once
      return nil if times.nil?

      count = times.to_i
      raise ArgumentError, "times must be a positive Integer" unless count.positive?

      count
    end

    def register_entry(entry)
      @monitor.synchronize { @entries.unshift(entry) }
      entry
    end

    def build_matcher(provider:, model:, prompt:, tool:, schema:, path:, after_result:)
      lambda do |req|
        next false if provider && req.provider != provider.to_sym
        next false if model && !match_pattern?(model, req.model)
        next false if prompt && !match_pattern?(prompt, req.prompt_text)
        next false if path && !match_pattern?(path, req.path)
        next false if tool && !match_tool?(req, tool, after_result)
        next false if schema && !match_schema?(req, schema)

        true
      end
    end

    def match_pattern?(pattern, value)
      case pattern
      when Regexp then pattern.match?(value.to_s)
      when String then value.to_s.include?(pattern)
      when Symbol then value.to_s == pattern.to_s
      when Proc then !!pattern.call(value)
      else pattern == value
      end
    end

    def match_tool?(req, tool, after_result)
      return false unless req.tool_names.include?(tool.to_s)
      return false if req.has_tool_results? && !after_result

      true
    end

    def match_schema?(req, spec)
      return false unless req.schema.is_a?(Hash)

      if spec.is_a?(Hash)
        props = spec[:properties] || spec["properties"]
        name = spec[:name] || spec["name"]
        return false if name && !match_pattern?(name, req.schema_name)

        if props
          required = Array(props).map(&:to_s)
          actual = req.schema_properties
          return false unless (required - actual).empty?
        end
        true
      elsif spec == true
        true
      else
        required = Array(spec).map(&:to_s)
        (required - req.schema_properties).empty?
      end
    end
  end
end
