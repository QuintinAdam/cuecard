# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)

require "json"
require "net/http"
require "uri"
require "webmock"
require "cuecard"
require "cuecard/rspec"

module SpecEchoProvider
  class Adapter < Cuecard::Providers::Base
    def name
      :echo
    end

    def base_urls
      ["https://echo.cuecard.test"]
    end

    def match?(method, path)
      method == "POST" && path == "/v1/echo"
    end

    def parse_request(env, body)
      Cuecard::Request.new(
        provider: :echo,
        endpoint: :echo,
        model: body["model"] || "echo-1",
        messages: body["messages"] || [],
        tools: Array(body["tools"]).map { |t| { name: t["name"], input_schema: t["input_schema"] } },
        tool_choice: body["tool_choice"] || { mode: :auto },
        stream: body["stream"] == true,
        raw_body: body,
        headers: extract_headers(env),
        path: env["PATH_INFO"],
        query: parse_query(env["QUERY_STRING"])
      )
    end

    def format_response(request, response)
      payload = {
        "model" => request.model,
        "text" => response.text,
        "json" => response.json,
        "tool_calls" => response.tool_calls
      }
      json_response(response.status, payload, response.headers)
    end

    def format_stream(request, response, delay: 0.0, chunk_count: 3)
      chunks = Cuecard::SSE.split_chunks(response.content_text, count: chunk_count)
      frames = chunks.map { |c| Cuecard::SSE.frame({ "delta" => c, "model" => request.model }) }
      frames << Cuecard::SSE.frame("[DONE]")
      sse_response(frames, delay: delay)
    end

    def format_error(status:, type:, message:, code: nil, retry_after: nil, request_id: nil)
      headers = {}
      headers["retry-after"] = retry_after.to_s if retry_after
      headers["request-id"] = request_id if request_id
      body = { "error" => { "type" => type, "code" => code, "message" => message } }
      json_response(status, body, headers)
    end
  end
end

RSpec.configure do |config|
  config.expect_with :rspec do |expectations|
    expectations.include_chain_clauses_in_custom_matcher_descriptions = true
  end
  config.mock_with :rspec do |mocks|
    mocks.verify_partial_doubles = true
  end
  config.disable_monkey_patching!
end
