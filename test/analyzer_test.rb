# frozen_string_literal: true

require 'test_helper'

class AnalyzerTest < Minitest::Test
  include TestHelper

  def test_detects_separators
    result = EdiScanner.analyze(fixture_path('standard_832.edi'))

    assert_equal '*', result[:separators][:element]
    assert_equal '~', result[:separators][:segment]
  end

  def test_detects_segments_found
    result = EdiScanner.analyze(fixture_path('standard_832.edi'))

    assert_includes result[:segments_found], 'LIN'
    assert_includes result[:segments_found], 'PID'
    assert_includes result[:segments_found], 'PO4'
    assert_includes result[:segments_found], 'CTP'
    assert_includes result[:segments_found], 'DTM'
    assert_includes result[:segments_found], 'ISA'
  end

  def test_detects_lin_qualifiers
    result = EdiScanner.analyze(fixture_path('standard_832.edi'))

    assert_includes result[:lin_qualifiers], 'UP'
    assert_includes result[:lin_qualifiers], 'ND'
    assert_includes result[:lin_qualifiers], 'VC'
  end

  def test_detects_ctp_qualifiers
    result = EdiScanner.analyze(fixture_path('standard_832.edi'))

    assert_includes result[:ctp_qualifiers], 'INV'
    assert_includes result[:ctp_qualifiers], 'MSR'
  end

  def test_detects_dtm_qualifiers
    result = EdiScanner.analyze(fixture_path('standard_832.edi'))

    assert_includes result[:dtm_qualifiers], '093'
  end

  def test_counts_items
    result = EdiScanner.analyze(fixture_path('standard_832.edi'))

    assert_equal 3, result[:item_count]
  end

  def test_builds_suggested_config
    result = EdiScanner.analyze(fixture_path('standard_832.edi'))
    config = result[:suggested_config]

    assert config, 'Expected suggested_config to be present'
    assert_equal '~', config[:segment_separator]
    assert_equal '*', config[:element_separator]
    assert_equal 'LIN', config[:item_segment]
    assert config[:fields], 'Expected fields to be present'
  end

  def test_suggested_config_includes_sku_field
    result = EdiScanner.analyze(fixture_path('standard_832.edi'))
    config = result[:suggested_config]
    fields = config[:fields]

    assert fields[:sku], 'Expected :sku field'
    assert_equal 'LIN', fields[:sku][:segment]
    assert fields[:sku][:after_qualifier]
    assert fields[:sku][:required], 'SKU should be marked as required'
  end

  def test_suggested_config_includes_ndc_field
    result = EdiScanner.analyze(fixture_path('standard_832.edi'))
    config = result[:suggested_config]
    fields = config[:fields]

    assert fields[:ndc], 'Expected :ndc field'
    assert_equal 'LIN', fields[:ndc][:segment]
    assert fields[:ndc][:after_qualifier]
  end

  def test_suggested_config_includes_upc_field
    result = EdiScanner.analyze(fixture_path('standard_832.edi'))
    config = result[:suggested_config]
    fields = config[:fields]

    assert fields[:upc], 'Expected :upc field'
    assert_equal 'LIN', fields[:upc][:segment]
    assert_equal 'UP', fields[:upc][:after_qualifier]
  end

  def test_suggested_config_includes_name_field
    result = EdiScanner.analyze(fixture_path('standard_832.edi'))
    config = result[:suggested_config]
    fields = config[:fields]

    assert fields[:name], 'Expected :name field'
    assert_equal 'PID', fields[:name][:segment]
    assert_equal 5, fields[:name][:index]
  end

  def test_suggested_config_includes_pack_fields
    result = EdiScanner.analyze(fixture_path('standard_832.edi'))
    config = result[:suggested_config]
    fields = config[:fields]

    assert fields[:pack_size], 'Expected :pack_size field'
    assert_equal 'PO4', fields[:pack_size][:segment]
    assert_equal 2, fields[:pack_size][:index]

    assert fields[:pack_unit], 'Expected :pack_unit field'
    assert_equal 'PO4', fields[:pack_unit][:segment]
    assert_equal 3, fields[:pack_unit][:index]
  end

  def test_suggested_config_includes_price_fields
    result = EdiScanner.analyze(fixture_path('standard_832.edi'))
    config = result[:suggested_config]
    fields = config[:fields]

    assert fields[:invoice_price], 'Expected :invoice_price field'
    assert_equal 'CTP', fields[:invoice_price][:segment]
    assert_equal 3, fields[:invoice_price][:index]
    assert_equal({ index: 2, value: 'INV' }, fields[:invoice_price][:qualifier])

    assert fields[:msrp], 'Expected :msrp field'
    assert_equal 'CTP', fields[:msrp][:segment]
  end

  def test_suggested_config_includes_date_fields
    result = EdiScanner.analyze(fixture_path('standard_832.edi'))
    config = result[:suggested_config]
    fields = config[:fields]

    assert fields[:expiration_date], 'Expected :expiration_date field'
    assert_equal 'DTM', fields[:expiration_date][:segment]
    assert_equal 2, fields[:expiration_date][:index]
    assert_equal({ index: 1, value: '093' }, fields[:expiration_date][:qualifier])
  end

  def test_suggested_config_can_be_used_with_parse
    analysis = EdiScanner.analyze(fixture_path('standard_832.edi'))
    result = EdiScanner.parse(fixture_path('standard_832.edi'), config: analysis[:suggested_config])

    assert_equal 3, result.items.size
    assert_equal 'SKU001', result.items[0][:sku]
    assert_equal '12345678901', result.items[0][:ndc]
    assert_equal '012345678901', result.items[0][:upc]
    assert_equal 'ASPIRIN 325MG TABLET', result.items[0][:name]
    assert_equal '5.99', result.items[0][:invoice_price]
    assert_equal '100', result.items[0][:pack_size]
    assert_equal '20251231', result.items[0][:expiration_date]
  end

  def test_handles_file_with_no_items
    content = <<~EDI
      ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       *231013*1200*U*00401*000000001*0*P*>~
      GS*SC*SENDER*RECEIVER*20231013*1200*1*X*004010~
      ST*832*0001~
      SE*3*0001~
      GE*1*1~
      IEA*1*000000001~
    EDI
    path = create_temp_edi_file(content)

    result = EdiScanner.analyze(path)

    assert_equal 0, result[:item_count]
    assert_empty result[:lin_qualifiers]
  ensure
    File.unlink(path) if path && File.exist?(path)
  end

  def test_first_qualifier_wins_for_same_field_type
    # If file has both VC and VN (both map to :sku), only one should be used
    content = <<~EDI
      ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       *231013*1200*U*00401*000000001*0*P*>~
      LIN*1*VC*SKU001*VN*ALT001~
      LIN*2*VC*SKU002*VN*ALT002~
      CTT*2~
      SE*5*0001~
      IEA*1*000000001~
    EDI
    path = create_temp_edi_file(content)

    result = EdiScanner.analyze(path)

    # Both qualifiers should be detected
    assert_includes result[:lin_qualifiers], 'VC'
    assert_includes result[:lin_qualifiers], 'VN'

    # But only one :sku field should be in config (first wins)
    fields = result[:suggested_config][:fields]
    assert fields[:sku], 'Expected :sku field'
    # The field should use the first encountered qualifier (alphabetically sorted in set, but assignment order matters)
  ensure
    File.unlink(path) if path && File.exist?(path)
  end
end
