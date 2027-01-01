# frozen_string_literal: true

require "net/http"

module Cuecard
  module Guard
    BLOCKED_HOSTS = {
      "api.anthropic.com" => "REAL_ANTHROPIC",
      "api.openai.com" => "REAL_OPENAI",
      "generativelanguage.googleapis.com" => "REAL_GEMINI"
    }.freeze

    module NetHTTPPatch
      def connect
        Cuecard::Guard.check!(address) if Cuecard::Guard.enabled?
        super
      end
    end

    @enabled = false
    @custom_hosts = {}
    @patched = false

    class << self
      def enable!
        install_net_http_patch!
        @enabled = true
      end

      def disable!
        @enabled = false
      end

      def enabled?
        @enabled
      end

      def blocked_hosts
        BLOCKED_HOSTS.merge(@custom_hosts)
      end

      def register_host(host, env_var)
        @custom_hosts[host.to_s.downcase] = env_var.to_s
      end

      def clear_custom_hosts!
        @custom_hosts.clear
      end

      def check!(host)
        return true unless enabled?
        return true if ENV["REAL_LLM"] == "1"

        normalized = host.to_s.downcase
        env_var = blocked_hosts[normalized]
        return true unless env_var
        return true if ENV[env_var] == "1"

        raise RealCallBlockedError, build_message(normalized, env_var)
      end

      private

      def install_net_http_patch!
        return if @patched

        Net::HTTP.prepend(NetHTTPPatch)
        @patched = true
      end

      def build_message(host, env_var)
        "Blocked outbound LLM request to #{host}. " \
          "Stub this call with Cuecard (include Cuecard::Minitest or Cuecard::RSpec), " \
          "or explicitly allow real calls with REAL_LLM=1 or #{env_var}=1."
      end
    end
  end
end
