# frozen_string_literal: true

require 'test_helper'

class EngineTest < Minitest::Test
  include TestHelper

  def test_parses_standard_file
    result = EdiScanner.parse(fixture_path('standard_832.edi')) do |config|
      config.add_field :sku, segment: 'LIN', after_qualifier: 'VC'
      config.add_field :ndc, segment: 'LIN', after_qualifier: 'ND'
      config.add_field :upc, segment: 'LIN', after_qualifier: 'UP'
      config.add_field :name, segment: 'PID', index: 5
      config.add_field :price, segment: 'CTP', index: 3, qualifier: { index: 2, value: 'INV' },
                               transform: ->(v) { v.to_f }
      config.add_field :pack_size, segment: 'PO4', index: 2
      config.add_field :pack_unit, segment: 'PO4', index: 3
    end

    assert_equal 3, result.item_count
    assert result.success?

    item1 = result.items[0]
    assert_equal 'SKU001', item1[:sku]
    assert_equal '12345678901', item1[:ndc]
    assert_equal '012345678901', item1[:upc]
    assert_equal 'ASPIRIN 325MG TABLET', item1[:name]
    assert_equal 5.99, item1[:price]
    assert_equal '100', item1[:pack_size]
    assert_equal 'EA', item1[:pack_unit]

    item2 = result.items[1]
    assert_equal 'SKU002', item2[:sku]
    assert_equal 12.50, item2[:price]
  end

  def test_streaming_mode
    items = EdiScanner.each(fixture_path('standard_832.edi')) do |config|
      config.add_field :sku, segment: 'LIN', after_qualifier: 'VC'
    end.map do |item|
      item
    end

    assert_equal 3, items.length
  end

  def test_collect_mode_gathers_all_prices
    result = EdiScanner.parse(fixture_path('standard_832.edi')) do |config|
      config.add_field :sku, segment: 'LIN', after_qualifier: 'VC'
      config.add_field :prices, segment: 'CTP', index: 3, collect: true,
                                transform: ->(v, els) { { type: els[2], value: v.to_f } }
    end

    item1 = result.items[0]
    assert_equal 2, item1[:prices].length
    assert_equal 'INV', item1[:prices][0][:type]
    assert_equal 5.99, item1[:prices][0][:value]
    assert_equal 'MSR', item1[:prices][1][:type]
    assert_equal 9.99, item1[:prices][1][:value]

    # Item 3 only has INV price
    item3 = result.items[2]
    assert_equal 1, item3[:prices].length
  end

  def test_required_field_generates_error
    result = EdiScanner.parse(fixture_path('missing_fields.edi')) do |config|
      config.add_field :sku, segment: 'LIN', after_qualifier: 'VC', required: true
      config.add_field :name, segment: 'PID', index: 5, required: true
    end

    # Item 3 has no PID segment
    item3 = result.items[2]
    assert item3[:_errors]
    assert_equal 1, item3[:_errors].length
    assert_equal :name, item3[:_errors][0].field_name
    assert_equal :missing_segment, item3[:_errors][0].error_type
  end

  def test_false_transform_value_is_preserved
    content = <<~EDI
      ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       *231013*1200*U*00401*000000001*0*P*>~
      ST*832*0001~
      LIN*1*VC*SKU001~
      REF*XX*~
      REF*XX*N~
      SE*5*0001~
    EDI
    path = create_temp_edi_file(content)

    result = EdiScanner.parse(path) do |config|
      config.add_field :active, segment: 'REF', index: 2,
                                qualifier: { index: 1, value: 'XX' },
                                required: true,
                                transform: ->(v) { v == 'Y' }
    end

    item = result.items[0]
    assert_equal false, item[:active]
    assert result.success?
  ensure
    File.unlink(path) if path && File.exist?(path)
  end

  def test_default_value_applied
    result = EdiScanner.parse(fixture_path('missing_fields.edi')) do |config|
      config.add_field :sku, segment: 'LIN', after_qualifier: 'VC'
      config.add_field :name, segment: 'PID', index: 5, default: 'UNKNOWN'
    end

    item3 = result.items[2]
    assert_equal 'UNKNOWN', item3[:name]
  end

  def test_skip_duplicates
    content = <<~EDI
      ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       *231013*1200*U*00401*000000001*0*P*>~
      ST*832*0001~
      LIN*1*VC*SKU001~
      LIN*2*VC*SKU002~
      LIN*3*VC*SKU001~
      SE*5*0001~
    EDI
    path = create_temp_edi_file(content)

    result = EdiScanner.parse(path, skip_duplicates: true) do |config|
      config.add_field :sku, segment: 'LIN', after_qualifier: 'VC'
    end

    assert_equal 2, result.item_count
    skus = result.items.map { |i| i[:sku] }
    assert_equal %w[SKU001 SKU002], skus
  ensure
    File.unlink(path) if path && File.exist?(path)
  end

  def test_custom_separators
    content = "ISA|00|          |00|          |ZZ|SENDER         |ZZ|RECEIVER       |231013|1200|U|00401|000000001|0|P|>^\nST|832|0001^\nLIN|1|VC|SKU001^\nSE|3|0001^\n"
    path = create_temp_edi_file(content)

    result = EdiScanner.parse(path) do |config|
      config.add_field :sku, segment: 'LIN', after_qualifier: 'VC'
    end

    assert_equal 1, result.item_count
    assert_equal 'SKU001', result.items[0][:sku]
  ensure
    File.unlink(path) if path && File.exist?(path)
  end

  def test_explicit_separator_override
    result = EdiScanner.parse(
      fixture_path('standard_832.edi'),
      segment_separator: '~',
      element_separator: '*',
      skip_detection: true
    ) do |config|
      config.add_field :sku, segment: 'LIN', after_qualifier: 'VC'
    end

    assert_equal 3, result.item_count
  end

  def test_returns_enumerator_without_block
    enumerator = EdiScanner.each(fixture_path('standard_832.edi')) do |config|
      config.add_field :sku, segment: 'LIN', after_qualifier: 'VC'
    end

    assert_kind_of Enumerator, enumerator
    assert_equal 3, enumerator.count
  end
end
