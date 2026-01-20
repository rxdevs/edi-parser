# frozen_string_literal: true

require 'test_helper'

class DefinitionTest < Minitest::Test
  def test_default_values
    definition = EdiScanner::Definition.new

    assert_equal '~', definition.segment_separator
    assert_equal '*', definition.element_separator
    assert_equal 'LIN', definition.item_segment
  end

  def test_add_field
    definition = EdiScanner::Definition.new
    field = definition.add_field(:sku, segment: 'LIN', after_qualifier: 'VC')

    assert_equal 1, definition.fields.length
    assert_equal :sku, field.name
  end

  def test_fields_indexed_by_segment
    definition = EdiScanner::Definition.new
    definition.add_field(:sku, segment: 'LIN', after_qualifier: 'VC')
    definition.add_field(:ndc, segment: 'LIN', after_qualifier: 'ND')
    definition.add_field(:price, segment: 'CTP', index: 3)
    definition.finalize!

    lin_fields = definition.fields_for_segment('LIN')
    ctp_fields = definition.fields_for_segment('CTP')
    pid_fields = definition.fields_for_segment('PID')

    assert_equal 2, lin_fields.length
    assert_equal 1, ctp_fields.length
    assert_equal 0, pid_fields.length
  end

  def test_has_fields_for
    definition = EdiScanner::Definition.new
    definition.add_field(:sku, segment: 'LIN', after_qualifier: 'VC')
    definition.finalize!

    assert definition.has_fields_for?('LIN')
    refute definition.has_fields_for?('CTP')
  end

  def test_cannot_add_field_after_finalize
    definition = EdiScanner::Definition.new
    definition.finalize!

    error = assert_raises(EdiScanner::ConfigurationError) do
      definition.add_field(:late, segment: 'LIN', index: 1)
    end

    assert_match(/after finalize/, error.message)
  end

  def test_to_h
    definition = EdiScanner::Definition.new
    definition.segment_separator = '^'
    definition.add_field(:sku, segment: 'LIN', after_qualifier: 'VC')

    hash = definition.to_h

    assert_equal '^', hash[:segment_separator]
    assert_equal 1, hash[:fields].length
  end
end
