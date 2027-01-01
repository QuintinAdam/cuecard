# frozen_string_literal: true

require "net/http"
require_relative "errors"

module Cuecard
  module Guard
    BLOCKED_HOSTS = {
      "api.anthropic.com" => "REAL_ANTHROPIC",
      "api.openai.com" => "REAL_OPENAI",
      "generativelanguage.googleapis.com" => "REAL_GEMINI"
    }.freeze

    module NetHTTPPatch
      def connect
        if Cuecard::Guard.enabled?
          Cuecard::Guard.check!(address)
          if respond_to?(:conn_address, true) && conn_address && conn_address != address
            Cuecard::Guard.check!(conn_address)
          end
        end
        super
      end
    end

    @mutex = Mutex.new
    @enabled = false
    @custom_hosts = {}
    @patched = false

    class << self
      def enable!
        @mutex.synchronize do
          install_net_http_patch!
          @enabled = true
        end
      end

      def disable!
        @mutex.synchronize { @enabled = false }
      end

      def enabled?
        @mutex.synchronize { @enabled }
      end

      def with_enabled
        previous = enabled?
        enable!
        yield
      ensure
        previous ? enable! : disable!
      end

      def with_disabled
        previous = enabled?
        disable!
        yield
      ensure
        previous ? enable! : disable!
      end

      def blocked_hosts
        @mutex.synchronize { BLOCKED_HOSTS.merge(@custom_hosts) }
      end

      def register_host(host, env_var)
        @mutex.synchronize { @custom_hosts[normalize_host(host)] = env_var.to_s }
      end

      def clear_custom_hosts!
        @mutex.synchronize { @custom_hosts.clear }
      end

      def check!(host)
        return true unless enabled?

        normalized = normalize_host(host)
        env_var = blocked_hosts[normalized]
        return true unless env_var
        return true if allowed_by_env?(env_var)

        raise RealCallBlockedError, build_message(normalized, env_var)
      end

      private

      def normalize_host(host)
        host.to_s.strip.downcase.sub(/\.+\z/, "").delete_prefix("[").delete_suffix("]")
      end

      def allowed_by_env?(env_var)
        return false if ENV[env_var] == "0"

        ENV[env_var] == "1" || ENV["REAL_LLM"] == "1"
      end

      def install_net_http_patch!
        return if @patched

        Net::HTTP.prepend(NetHTTPPatch)
        @patched = true
      end

      def build_message(host, env_var)
        "Blocked outbound LLM request to #{host}. " \
          "Stub this call with Cuecard (include Cuecard::Minitest or Cuecard::RSpec), " \
          "point your SDK at a local Cuecard server, disable the guard with " \
          "Cuecard.config.real_call_guard = false / Cuecard::Guard.disable!, " \
          "or explicitly allow real calls with REAL_LLM=1 or #{env_var}=1."
      end
    end
  end
end
