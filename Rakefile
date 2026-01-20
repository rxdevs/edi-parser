# frozen_string_literal: true

require 'rake/testtask'
require 'rubocop/rake_task'

Rake::TestTask.new(:test) do |t|
  t.libs << 'test'
  t.libs << 'lib'
  t.test_files = FileList['test/**/*_test.rb']
end

RuboCop::RakeTask.new

task default: %i[test rubocop]

desc 'Start an interactive console with the gem loaded'
task :console do
  require 'irb'
  require_relative 'lib/edi_scanner'
  ARGV.clear
  IRB.start(__FILE__)
end
