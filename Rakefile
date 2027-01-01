# frozen_string_literal: true

require "rake/testtask"
require "rspec/core/rake_task"
require "rubocop/rake_task"

Rake::TestTask.new(:test) do |t|
  t.libs << "test" << "lib"
  t.pattern = "test/**/*_test.rb"
  t.verbose = false
end

RSpec::Core::RakeTask.new(:spec) do |t|
  t.pattern = "spec/**/*_spec.rb"
end

RuboCop::RakeTask.new(:rubocop)

task default: %i[test spec rubocop]
