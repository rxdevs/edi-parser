# frozen_string_literal: true

require 'test_helper'

# Every type follows the rules in AGENTS.md. A new one is checked here without a change to this file.
class ParserContractTest < Minitest::Test
  BASE = EdiScanner::Base::Parser
  SETTINGS = %i[document_type item_segment summary_segments codes_start lists].freeze
  RULE_KEYS = %i[segment index after_qualifier qualifier type].freeze
  TYPES = [nil, :text, :decimal, :cents, :integer, :date].freeze

  BASE.subclasses.each do |parser|
    defaults = parser::DEFAULTS
    sections = defaults.except(*SETTINGS)
    number = defaults[:document_type]

    define_method("test_#{number}_is_named_after_its_type") do
      file = parser.name.split('::').last.gsub(/([a-z])([A-Z0-9])/, '\1_\2').downcase

      assert parser.name.end_with?(number)
      assert_path_exists File.expand_path("../lib/edi_scanner/#{file}.rb", __dir__)
    end

    define_method("test_#{number}_replaces_only_build_document") do
      replaced = parser.private_instance_methods(false) & BASE.private_instance_methods

      assert_empty parser.public_instance_methods(false)
      assert_empty replaced - [:build_document]
      assert_empty parser.subclasses, 'a type never inherits from another type'
    end

    define_method("test_#{number}_rules_are_plain_data") do
      assert_predicate defaults, :frozen?
      assert Marshal.dump(defaults), 'a lambda would raise here'
      sections.each_value.flat_map(&:to_a).each do |name, rule|
        assert_empty rule.keys - RULE_KEYS, name
        assert rule[:segment], name
        assert_includes TYPES, rule[:type], name
        assert rule.key?(:index) ^ rule.key?(:after_qualifier), "#{name} needs index or after_qualifier, not both"
      end
    end

    define_method("test_#{number}_lists_name_real_sections") do
      assert_empty defaults[:lists].flat_map { |part, lists| [part, *lists.values] } - sections.keys
    end
  end
end
