# frozen_string_literal: true

require "time"

module Cuecard
  class Request
    USER_ROLES = %w[user human].freeze

    attr_reader :provider, :endpoint, :model, :system, :messages, :prompt_text,
                :schema, :schema_name, :tools, :tool_choice, :images_count,
                :documents_count, :raw_body, :headers, :path, :query, :received_at

    def initialize(
      provider:,
      endpoint:,
      model: nil,
      system: nil,
      messages: [],
      prompt_text: nil,
      schema: nil,
      schema_name: nil,
      json_mode: false,
      tools: [],
      tool_choice: { mode: :auto, name: nil },
      stream: false,
      images_count: 0,
      documents_count: 0,
      has_tool_results: false,
      raw_body: {},
      headers: {},
      path: "",
      query: {},
      received_at: Time.now.utc
    )
      @provider = provider.to_sym
      @endpoint = endpoint.to_sym
      @model = model.to_s
      @system = system
      @messages = Array(messages)
      @prompt_text = prompt_text.nil? ? extract_prompt_text(@messages) : prompt_text.to_s
      @schema = schema
      @schema_name = schema_name
      @json_mode = json_mode ? true : false
      @tools = Array(tools)
      @tool_choice = normalize_tool_choice(tool_choice)
      @stream = stream ? true : false
      @images_count = images_count.to_i
      @documents_count = documents_count.to_i
      @has_tool_results = has_tool_results ? true : false
      @raw_body = raw_body || {}
      @headers = headers || {}
      @path = path.to_s
      @query = query || {}
      @received_at = received_at
    end

    def stream?
      @stream
    end

    def json_mode?
      @json_mode || !@schema.nil?
    end

    def has_tool_results?
      @has_tool_results
    end

    def schema_properties
      return [] unless @schema.is_a?(Hash)

      collect_schema_properties(@schema, @schema, Set.new).uniq
    end

    def tool_names
      @tools.filter_map do |tool|
        next unless tool.is_a?(Hash)

        name = tool[:name] || tool["name"]
        name&.to_s
      end
    end

    def forced_tool?
      %i[any required tool].include?(@tool_choice[:mode])
    end

    def to_h
      {
        "provider" => @provider.to_s,
        "endpoint" => @endpoint.to_s,
        "model" => @model,
        "system" => @system,
        "prompt_text" => @prompt_text,
        "schema_name" => @schema_name,
        "schema_properties" => schema_properties,
        "json_mode" => json_mode?,
        "tools" => tool_names,
        "tool_choice" => @tool_choice.transform_keys(&:to_s).transform_values { |v| v.is_a?(Symbol) ? v.to_s : v },
        "stream" => @stream,
        "images_count" => @images_count,
        "documents_count" => @documents_count,
        "has_tool_results" => @has_tool_results,
        "path" => @path,
        "received_at" => @received_at.iso8601(3)
      }
    end

    private

    def collect_schema_properties(node, root, visited)
      return [] unless node.is_a?(Hash)

      keys = []
      if node.key?("$ref")
        ref = node["$ref"].to_s
        unless visited.include?(ref)
          resolved = resolve_local_ref(ref, root)
          keys.concat(collect_schema_properties(resolved, root, visited | Set[ref])) if resolved
        end
      end

      props = node["properties"] || node[:properties]
      keys.concat(props.keys.map(&:to_s)) if props.is_a?(Hash)

      %w[allOf anyOf oneOf].each do |combinator|
        branches = node[combinator] || node[combinator.to_sym]
        next unless branches.is_a?(Array)

        branches.each { |branch| keys.concat(collect_schema_properties(branch, root, visited)) }
      end
      keys
    end

    def resolve_local_ref(ref, root)
      return nil unless ref.start_with?("#/")

      ref.delete_prefix("#/").split("/", -1).reduce(root) do |current, seg|
        key = seg.gsub("~1", "/").gsub("~0", "~")
        break nil unless current.is_a?(Hash) && (current.key?(key) || current.key?(key.to_sym))

        current.key?(key) ? current[key] : current[key.to_sym]
      end
    end

    def normalize_tool_choice(choice)
      return { mode: :auto, name: nil } unless choice.is_a?(Hash)

      raw_mode = choice[:mode] || choice["mode"] || :auto
      mode = raw_mode.is_a?(String) || raw_mode.is_a?(Symbol) ? raw_mode.to_sym : :auto
      {
        mode: mode,
        name: choice[:name] || choice["name"]
      }
    end

    def extract_prompt_text(msgs)
      msgs.filter_map do |msg|
        next unless msg.is_a?(Hash)

        role = (msg[:role] || msg["role"]).to_s
        next unless USER_ROLES.include?(role)

        content = msg[:content] || msg["content"]
        content.is_a?(String) ? content : nil
      end.join("\n")
    end
  end
end
