# frozen_string_literal: true

require_relative "lib/cuecard/version"

Gem::Specification.new do |spec|
  spec.name = "cuecard"
  spec.version = Cuecard::VERSION
  spec.authors = ["Quintin Adam"]
  spec.email = ["quintin@users.noreply.github.com"]

  spec.summary = "Schema-aware local mock LLM server and test harness for Ruby and Rails"
  spec.description = <<~DESC.strip
    Cuecard is a zero-Rails, pure-Rack mock LLM server and test harness for Ruby and Rails.
    It reads incoming JSON Schemas and tool definitions on the fly to synthesize deterministic
    replies across Anthropic Messages, OpenAI Responses & Chat Completions, Google Gemini,
    and RubyLLM — both in-process via WebMock (.to_rack) for Minitest/RSpec and as a local
    HTTP server with live SSE streaming and filesystem fault-injection flags for development.
  DESC
  spec.homepage = "https://github.com/QuintinAdam/cuecard"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.2.0"

  spec.metadata = {
    "homepage_uri" => spec.homepage,
    "source_code_uri" => spec.homepage,
    "changelog_uri" => "#{spec.homepage}/blob/main/CHANGELOG.md",
    "bug_tracker_uri" => "#{spec.homepage}/issues",
    "documentation_uri" => "https://quintinadam.github.io/cuecard/guide/",
    "rubygems_mfa_required" => "true"
  }

  spec.files = Dir.glob(
    "{exe,lib,skills,templates}/**/*",
    File::FNM_DOTMATCH
  ).reject { |path| File.directory?(path) } + %w[
    LICENSE
    README.md
    CHANGELOG.md
  ].select { |path| File.exist?(path) }

  spec.bindir = "exe"
  spec.executables = ["cuecard"]
  spec.require_paths = ["lib"]

  spec.add_dependency "rack", ">= 2.2", "< 4.0"
end
