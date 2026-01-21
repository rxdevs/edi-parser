# frozen_string_literal: true

require 'test_helper'

class HashConfigTest < Minitest::Test
  include TestHelper

  # ==========================================
  # Definition#from_hash tests
  # ==========================================

  def test_from_hash_with_fields_hash
    definition = EdiScanner::Definition.new
    definition.from_hash(
      segment_separator: '^',
      element_separator: '|',
      item_segment: 'ITM',
      fields: {
        sku: { segment: 'LIN', after_qualifier: 'VC', required: true },
        price: { segment: 'CTP', index: 3 }
      }
    )

    assert_equal '^', definition.segment_separator
    assert_equal '|', definition.element_separator
    assert_equal 'ITM', definition.item_segment
    assert_equal 2, definition.fields.length
    assert_equal :sku, definition.fields[0].name
    assert_equal :price, definition.fields[1].name
  end

  def test_from_hash_with_fields_array
    definition = EdiScanner::Definition.new
    definition.from_hash(
      fields: [
        { name: :sku, segment: 'LIN', after_qualifier: 'VC' },
        { name: :ndc, segment: 'LIN', after_qualifier: 'ND' }
      ]
    )

    assert_equal 2, definition.fields.length
    assert_equal :sku, definition.fields[0].name
    assert_equal :ndc, definition.fields[1].name
  end

  def test_from_hash_with_string_keys
    definition = EdiScanner::Definition.new
    definition.from_hash(
      'segment_separator' => '~',
      'fields' => {
        'sku' => { 'segment' => 'LIN', 'after_qualifier' => 'VC' }
      }
    )

    assert_equal '~', definition.segment_separator
    assert_equal :sku, definition.fields[0].name
  end

  def test_from_hash_with_nested_string_keys
    definition = EdiScanner::Definition.new
    definition.from_hash(
      'fields' => {
        'price' => {
          'segment' => 'CTP',
          'index' => 3,
          'qualifier' => {
            'index' => 2,
            'value' => 'INV'
          }
        }
      }
    )

    field = definition.fields.first
    assert_equal :price, field.name
    assert_equal 'CTP', field.segment
    assert_equal({ index: 2, value: 'INV' }, field.qualifier)
  end

  def test_from_hash_inside_dsl_block
    result = EdiScanner.parse(fixture_path('standard_832.edi')) do |config|
      # Load base config from hash
      config.from_hash(
        fields: {
          sku: { segment: 'LIN', after_qualifier: 'VC' },
          ndc: { segment: 'LIN', after_qualifier: 'ND' }
        }
      )
      # Add additional fields via DSL
      config.add_field :price, segment: 'CTP', index: 3,
                               qualifier: { index: 2, value: 'INV' },
                               transform: ->(v) { v.to_f }
    end

    assert_equal 3, result.item_count
    assert_equal 'SKU001', result.items[0][:sku]
    assert_equal '12345678901', result.items[0][:ndc]
    assert_equal 5.99, result.items[0][:price]
  end

  # ==========================================
  # EdiScanner.parse with config: option
  # ==========================================

  def test_parse_with_config_hash
    result = EdiScanner.parse(fixture_path('standard_832.edi'), config: {
                                fields: {
                                  sku: { segment: 'LIN', after_qualifier: 'VC' },
                                  price: { segment: 'CTP', index: 3, qualifier: { index: 2, value: 'INV' } }
                                }
                              })

    assert_equal 3, result.item_count
    assert_equal 'SKU001', result.items[0][:sku]
    assert_equal '5.99', result.items[0][:price] # No transform, so string
  end

  def test_each_with_config_hash
    items = EdiScanner.each(fixture_path('standard_832.edi'), config: {
                              fields: {
                                sku: { segment: 'LIN', after_qualifier: 'VC' }
                              }
                            }).to_a

    assert_equal 3, items.length
    assert_equal 'SKU001', items[0][:sku]
  end

  # ==========================================
  # Edge cases
  # ==========================================

  def test_from_hash_returns_self_for_chaining
    definition = EdiScanner::Definition.new
    result = definition.from_hash(fields: { sku: { segment: 'LIN', index: 1 } })

    assert_same definition, result
  end
end
