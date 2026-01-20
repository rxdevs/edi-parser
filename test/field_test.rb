# frozen_string_literal: true

require 'test_helper'

class FieldTest < Minitest::Test
  def test_index_mode_extraction
    field = EdiScanner::Field.new(:price, segment: 'CTP', index: 3)

    elements = ['CTP', '', 'INV', '10.50']
    assert field.index_mode?
    refute field.qualifier_mode?
    assert_equal '10.50', field.extract(elements)
  end

  def test_qualifier_mode_extraction
    field = EdiScanner::Field.new(:sku, segment: 'LIN', after_qualifier: 'VC')

    elements = %w[LIN 1 UP 012345 ND 11111 VC SKU001]
    refute field.index_mode?
    assert field.qualifier_mode?
    assert_equal 'SKU001', field.extract(elements)
  end

  def test_qualifier_filter
    field = EdiScanner::Field.new(:invoice_price,
                                  segment: 'CTP',
                                  index: 3,
                                  qualifier: { index: 2, value: 'INV' })

    inv_elements = ['CTP', '', 'INV', '10.50']
    msr_elements = ['CTP', '', 'MSR', '15.00']

    assert field.matches_qualifier?(inv_elements)
    refute field.matches_qualifier?(msr_elements)
    assert_equal '10.50', field.extract(inv_elements)
  end

  def test_transform_single_arg
    field = EdiScanner::Field.new(:price,
                                  segment: 'CTP',
                                  index: 3,
                                  transform: ->(v) { v.to_f })

    elements = ['CTP', '', 'INV', '10.50']
    assert_equal 10.50, field.extract(elements)
  end

  def test_transform_with_elements
    field = EdiScanner::Field.new(:price_info,
                                  segment: 'CTP',
                                  index: 3,
                                  transform: ->(v, els) { { type: els[2], value: v.to_f } })

    elements = ['CTP', '', 'INV', '10.50']
    result = field.extract(elements)

    assert_equal 'INV', result[:type]
    assert_equal 10.50, result[:value]
  end

  def test_returns_nil_for_missing_index
    field = EdiScanner::Field.new(:missing, segment: 'CTP', index: 10)

    elements = %w[CTP INV 10.50]
    assert_nil field.extract(elements)
  end

  def test_returns_nil_for_missing_qualifier
    field = EdiScanner::Field.new(:missing, segment: 'LIN', after_qualifier: 'XX')

    elements = %w[LIN 1 UP 012345 VC SKU001]
    assert_nil field.extract(elements)
  end

  def test_validation_requires_index_or_qualifier
    error = assert_raises(EdiScanner::ConfigurationError) do
      EdiScanner::Field.new(:bad, segment: 'LIN')
    end

    assert_match(/must have either :index or :after_qualifier/, error.message)
  end

  def test_validation_rejects_both_index_and_qualifier
    error = assert_raises(EdiScanner::ConfigurationError) do
      EdiScanner::Field.new(:bad, segment: 'LIN', index: 1, after_qualifier: 'VC')
    end

    assert_match(/cannot have both/, error.message)
  end

  def test_to_h
    field = EdiScanner::Field.new(:sku,
                                  segment: 'LIN',
                                  after_qualifier: 'VC',
                                  required: true)

    hash = field.to_h
    assert_equal :sku, hash[:name]
    assert_equal 'LIN', hash[:segment]
    assert_equal 'VC', hash[:after_qualifier]
    assert hash[:required]
  end
end
