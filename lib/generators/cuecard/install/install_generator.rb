# frozen_string_literal: true

if defined?(Rails::Generators::Base)
  require "rails/generators"

  module Cuecard
    module Generators
      class InstallGenerator < ::Rails::Generators::Base
        source_root File.expand_path("templates", __dir__)

        desc "Install Cuecard config, initializer, and executable wrapper"

        def copy_config
          template "cuecard.rb.tt", "config/cuecard.rb"
        end

        def copy_initializer
          template "initializer.rb.tt", "config/initializers/cuecard.rb"
        end

        def copy_binstub
          template "bin_cuecard.tt", "bin/cuecard"
          chmod "bin/cuecard", 0o755
        end
      end
    end
  end
end
