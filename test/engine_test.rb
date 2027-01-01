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

  def test_validation_error_for_invalid_price
    content = <<~EDI
      ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       *231013*1200*U*00401*000000001*0*P*>~
      ST*832*0001~
      LIN*1*VC*SKU001~
      CTP*ZZ*INV*ABC~
      SE*4*0001~
    EDI
    path = create_temp_edi_file(content)

    result = EdiScanner.parse(path) do |config|
      config.add_field :sku, segment: 'LIN', after_qualifier: 'VC', required: true
      config.add_field :price,
                       segment: 'CTP',
                       index: 3,
                       qualifier: { index: 2, value: 'INV' },
                       validate: ->(raw) { raw.match?(/\A\d+(\.\d+)?\z/) || "Invalid price format: '#{raw}'" },
                       transform: ->(v) { v.to_f }
    end

    item = result.items[0]
    assert_nil item[:price]
    assert item[:_errors]
    assert_equal :invalid_format, item[:_errors][0].error_type
    assert_match(/Invalid price format/, item[:_errors][0].message)
  ensure
    File.unlink(path) if path && File.exist?(path)
  end

  def test_optional_field_blank_value_emits_error_when_enabled
    content = <<~EDI
      ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       *231013*1200*U*00401*000000001*0*P*>~
      ST*832*0001~
      LIN*1*ND**VC*SKU001~
      SE*3*0001~
    EDI
    path = create_temp_edi_file(content)

    result = EdiScanner.parse(path) do |config|
      config.add_field :sku, segment: 'LIN', after_qualifier: 'VC'
      config.add_field :ndc, segment: 'LIN', after_qualifier: 'ND', error_on_blank: true
    end

    item = result.items[0]
    assert_nil item[:ndc]
    assert item[:_errors]
    assert_equal :missing_value, item[:_errors][0].error_type
    assert_equal :ndc, item[:_errors][0].field_name
  ensure
    File.unlink(path) if path && File.exist?(path)
  end

  def test_required_after_qualifier_missing_reports_qualifier_not_found
    content = <<~EDI
      ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       *231013*1200*U*00401*000000001*0*P*>~
      ST*832*0001~
      LIN*1*UP*012345678901~
      SE*3*0001~
    EDI
    path = create_temp_edi_file(content)

    result = EdiScanner.parse(path) do |config|
      config.add_field :sku, segment: 'LIN', after_qualifier: 'VC', required: true
    end

    item = result.items[0]
    assert item[:_errors]
    assert_equal :qualifier_not_found, item[:_errors][0].error_type
    assert_equal "Qualifier 'VC' not found in LIN segment", item[:_errors][0].message
  ensure
    File.unlink(path) if path && File.exist?(path)
  end

  def test_required_value_blank_reports_missing_value
    content = <<~EDI
      ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       *231013*1200*U*00401*000000001*0*P*>~
      ST*832*0001~
      LIN*1*VC*~
      SE*3*0001~
    EDI
    path = create_temp_edi_file(content)

    result = EdiScanner.parse(path) do |config|
      config.add_field :sku, segment: 'LIN', after_qualifier: 'VC', required: true
    end

    item = result.items[0]
    error = item[:_errors].find { |e| e.field_name == :sku }
    assert_equal 1, item[:_errors].length
    assert_equal :missing_value, error.error_type
    assert_equal "Required field 'sku' not found in LIN segment", error.message
  ensure
    File.unlink(path) if path && File.exist?(path)
  end

  def test_fail_fast_skips_remaining_segments_for_item
    content = <<~EDI
      ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       *231013*1200*U*00401*000000001*0*P*>~
      ST*832*0001~
      LIN*1*UP*012345678901~
      PID*F****SHOULD_NOT_PARSE~
      LIN*2*VC*SKU002~
      PID*F****NAME_TWO~
      SE*6*0001~
    EDI
    path = create_temp_edi_file(content)

    result = EdiScanner.parse(path, fail_fast_fields: [:sku]) do |config|
      config.add_field :sku, segment: 'LIN', after_qualifier: 'VC', required: true
      config.add_field :name, segment: 'PID', index: 5
    end

    item1 = result.items[0]
    item2 = result.items[1]
    assert_nil item1[:name]
    assert_equal 'NAME_TWO', item2[:name]
  ensure
    File.unlink(path) if path && File.exist?(path)
  end

  def test_fail_fast_required_scope_item_segment_only
    content = <<~EDI
      ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       *231013*1200*U*00401*000000001*0*P*>~
      ST*832*0001~
      LIN*1*VC*SKU001~
      PID*F****~
      PO4*1*10*EA~
      SE*5*0001~
    EDI
    path = create_temp_edi_file(content)

    result = EdiScanner.parse(path, fail_fast_required: true, fail_fast_required_scope: :item_segment) do |config|
      config.add_field :sku, segment: 'LIN', after_qualifier: 'VC', required: true
      config.add_field :name, segment: 'PID', index: 5, required: true
      config.add_field :pack_size, segment: 'PO4', index: 2
    end

    item = result.items[0]
    assert_equal '10', item[:pack_size]
  ensure
    File.unlink(path) if path && File.exist?(path)
  end

  def test_fail_fast_does_not_trigger_when_field_already_set
    # Regression: a later blank segment for a fail_fast field should not abort
    # if the field was already set by an earlier segment.
    content = <<~EDI
      ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       *231013*1200*U*00401*000000001*0*P*>~
      ST*832*0001~
      LIN*1*VC*SKU001*ND*12345~
      PID*F****ASPIRIN~
      CTP*ZZ*INV*5.99~
      CTP*ZZ*NET*~
      SE*5*0001~
    EDI
    path = create_temp_edi_file(content)

    result = EdiScanner.parse(path, fail_fast_fields: [:price]) do |config|
      config.add_field :sku, segment: 'LIN', after_qualifier: 'VC', required: true
      config.add_field :name, segment: 'PID', index: 5
      config.add_field :price, segment: 'CTP', index: 3,
                               qualifier: { index: 2, value: %w[INV NET] },
                               transform: ->(v) { v.to_f },
                               required: true
    end

    assert_equal 1, result.items.count
    item = result.items[0]
    assert_equal 'SKU001', item[:sku]
    assert_equal 'ASPIRIN', item[:name]
    assert_equal 5.99, item[:price]
  ensure
    File.unlink(path) if path && File.exist?(path)
  end

  def test_validation_error_does_not_produce_duplicate_missing_error
    # Regression: a required field with a validation error should not also
    # get a :missing_segment error at finalize time.
    content = <<~EDI
      ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       *231013*1200*U*00401*000000001*0*P*>~
      ST*832*0001~
      LIN*1*VC*SKU001~
      CTP*ZZ*INV*ABC~
      SE*4*0001~
    EDI
    path = create_temp_edi_file(content)

    result = EdiScanner.parse(path) do |config|
      config.add_field :sku, segment: 'LIN', after_qualifier: 'VC', required: true
      config.add_field :price, segment: 'CTP', index: 3,
                               qualifier: { index: 2, value: 'INV' },
                               validate: ->(raw) { raw.match?(/\A\d+(\.\d+)?\z/) || "Invalid price: #{raw}" },
                               transform: ->(v) { v.to_f },
                               required: true
    end

    item = result.items[0]
    assert_nil item[:price]
    errors = item[:_errors]
    price_errors = errors.select { |e| e.field_name == :price }
    assert_equal 1, price_errors.count, "Expected exactly 1 price error, got: #{price_errors.map(&:error_type)}"
    assert_equal :invalid_format, price_errors[0].error_type
  ensure
    File.unlink(path) if path && File.exist?(path)
  end

  def test_missing_segment_error_includes_line_number
    content = <<~EDI
      ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       *231013*1200*U*00401*000000001*0*P*>~
      ST*832*0001~
      LIN*1*VC*SKU001~
      PO4*1*10*EA~
      SE*4*0001~
    EDI
    path = create_temp_edi_file(content)

    result = EdiScanner.parse(path) do |config|
      config.add_field :sku, segment: 'LIN', after_qualifier: 'VC', required: true
      config.add_field :name, segment: 'PID', index: 5, required: true
    end

    item = result.items[0]
    error = item[:_errors].find { |e| e.field_name == :name }
    refute_nil error.line_number
    assert_equal 3, error.line_number
    assert_match(/LIN/, error.raw_segment)
    assert_equal "Required field 'name' (PID) not found", error.message
  ensure
    File.unlink(path) if path && File.exist?(path)
  end

  def test_qualifier_not_found_includes_line_number
    content = <<~EDI
      ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       *231013*1200*U*00401*000000001*0*P*>~
      ST*832*0001~
      LIN*1*VC*SKU001~
      CTP*ZZ*INV*5.99~
      SE*4*0001~
    EDI
    path = create_temp_edi_file(content)

    result = EdiScanner.parse(path) do |config|
      config.add_field :sku, segment: 'LIN', after_qualifier: 'VC', required: true
      config.add_field :price, segment: 'CTP', index: 3,
                               qualifier: { index: 2, value: 'NET' },
                               required: true
    end

    item = result.items[0]
    error = item[:_errors].find { |e| e.field_name == :price }
    refute_nil error.line_number
    assert_equal :qualifier_not_found, error.error_type
    assert_equal 4, error.line_number
    assert_match(/CTP/, error.raw_segment)
  ensure
    File.unlink(path) if path && File.exist?(path)
  end

  def test_enhance_items_adds_status_and_errors
    content = <<~EDI
      ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       *231013*1200*U*00401*000000001*0*P*>~
      ST*832*0001~
      LIN*1*UP*012345678901~
      SE*3*0001~
    EDI
    path = create_temp_edi_file(content)

    result = EdiScanner.parse(path, enhance_items: true) do |config|
      config.add_field :sku, segment: 'LIN', after_qualifier: 'VC', required: true
    end

    item = result.items[0]
    assert_equal :failed, item[:parsing_status]
    assert item[:has_errors]
    assert_equal [:sku], item[:required_fields_missing]
    assert_equal :qualifier_not_found, item[:parsing_errors][0][:type]
  ensure
    File.unlink(path) if path && File.exist?(path)
  end

  def test_keeps_valid_utf8_text
    path = create_temp_edi_file("ST*832*0001~LIN**VC*SKU001~PID*F****DRUG 100 \u00B5g~SE*3*0001~")
    items = EdiScanner.each(path) { |config| name_fields(config) }.to_a

    assert_equal "DRUG 100 \u00B5g", items[0][:name]
  ensure
    File.unlink(path) if path && File.exist?(path)
  end

  def test_drops_invalid_bytes_without_failing_the_file
    content = "ST*832*0001~LIN**VC*SKU001~PID*F****DRUG 100 \xB5g~LIN**VC*SKU002~PID*F****NEXT~SE*5*0001~".b
    path = create_temp_edi_file(content)

    [nil, 'UTF-8'].each do |encoding|
      options = encoding ? { encoding: encoding } : {}
      items = EdiScanner.each(path, **options) { |config| name_fields(config) }.to_a

      assert_equal ['DRUG 100 g', 'NEXT'], items.map { |item| item[:name] }, "encoding: #{encoding.inspect}"
    end
  ensure
    File.unlink(path) if path && File.exist?(path)
  end

  private

  def name_fields(config)
    config.add_field :sku, segment: 'LIN', after_qualifier: 'VC'
    config.add_field :name, segment: 'PID', index: 5
  end
end
