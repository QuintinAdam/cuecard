# frozen_string_literal: true

require "json"
require "securerandom"

module Cuecard
  class Response
    attr_reader :text, :json, :tool_calls, :error, :status, :stop_reason,
                :usage, :chunks, :delay, :headers

    def initialize(
      text: nil,
      json: nil,
      tool_calls: nil,
      error: nil,
      status: 200,
      stop_reason: nil,
      usage: nil,
      chunks: nil,
      delay: nil,
      headers: {}
    )
      @text = text
      @json = json
      @tool_calls = tool_calls ? Array(tool_calls) : nil
      @error = error
      @status = status
      @stop_reason = stop_reason
      @usage = usage || { input_tokens: 12, output_tokens: 16 }
      @chunks = chunks
      @delay = delay
      @headers = headers || {}
    end

    def error?
      !@error.nil?
    end

    def tool_call?
      !@tool_calls.nil? && !@tool_calls.empty?
    end

    def json?
      !@json.nil?
    end

    def content_text
      return @text unless @text.nil?
      return JSON.generate(@json) unless @json.nil?

      ""
    end

    def self.coerce(value)
      case value
      when Response
        value
      when Hash, Array
        new(json: value)
      when String
        new(text: value)
      when NilClass
        nil
      else
        new(text: value.to_s)
      end
    end

    def self.text(content, **)
      new(text: content.to_s, **)
    end

    def self.json(data, **)
      new(json: data, **)
    end

    RESERVED_TOOL_OPTIONS = %i[status usage chunks delay headers].freeze

    def self.tool_call(name, arguments = nil, id: nil, text: nil, **extra)
      opts = extra.slice(*RESERVED_TOOL_OPTIONS)
      kw_args = extra.except(*RESERVED_TOOL_OPTIONS)
      merged_args = (arguments.is_a?(Hash) ? arguments : {}).merge(kw_args)
      call = {
        id: id || "call_cuecard_#{SecureRandom.hex(6)}",
        name: name.to_s,
        arguments: stringify_keys(merged_args)
      }
      new(tool_calls: [call], text: text, stop_reason: "tool_use", **opts)
    end

    def self.tool_calls(calls, text: nil, **)
      normalized = Array(calls).map do |call|
        {
          id: call[:id] || call["id"] || "call_cuecard_#{SecureRandom.hex(6)}",
          name: (call[:name] || call["name"]).to_s,
          arguments: stringify_keys(call[:arguments] || call["arguments"] || call[:input] || call["input"] || {})
        }
      end
      new(tool_calls: normalized, text: text, stop_reason: "tool_use", **)
    end

    def self.error(status, message, type: nil, code: nil, retry_after: nil, headers: {})
      err = {
        status: status.to_i,
        message: message.to_s,
        type: type,
        code: code,
        retry_after: retry_after
      }
      new(error: err, status: status.to_i, headers: headers)
    end

    def self.stringify_keys(value)
      case value
      when Hash
        value.each_with_object({}) { |(k, v), out| out[k.to_s] = stringify_keys(v) }
      when Array
        value.map { |item| stringify_keys(item) }
      else
        value
      end
    end
  end
end
