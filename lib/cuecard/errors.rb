# frozen_string_literal: true

module Cuecard
  class Error < StandardError; end
  class ConfigurationError < Error; end
  class ProviderNotFoundError < Error; end
  class RealCallBlockedError < Error; end
end
