# frozen_string_literal: true

require_relative "../cuecard" unless defined?(Cuecard) && Cuecard.respond_to?(:config)
require_relative "guard"

if defined?(Rails::Railtie)
  module Cuecard
    class Railtie < ::Rails::Railtie
      config.after_initialize do
        Cuecard::Guard.enable! if ::Rails.env.test? && Cuecard.config.real_call_guard
      end

      generators do
        require_relative "../generators/cuecard/install/install_generator"
      end
    end
  end
end
