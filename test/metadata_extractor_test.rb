# frozen_string_literal: true

require 'test_helper'

class MetadataExtractorTest < Minitest::Test
  include TestHelper

  def test_extracts_builtin_metadata
    metadata = EdiScanner::MetadataExtractor.extract(fixture_path('standard_832.edi'))

    assert metadata[:is_832]
    assert_equal 'PC', metadata[:catalog_type]
    assert_equal '987654321', metadata[:external_customer_id]
  end

  def test_external_customer_id_from_n1_by
    # N1*BY*PHARMACY INC*91*987654321 in the fixture
    metadata = EdiScanner::MetadataExtractor.extract(fixture_path('standard_832.edi'))

    assert_equal '987654321', metadata[:external_customer_id]
  end

  def test_external_customer_id_nil_when_no_n1_by
    content = <<~EDI
      ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       *231013*1200*U*00401*000000001*0*P*>~
      ST*832*0001~
      BCT*PC~
      N1*VN*VENDOR*91*123456~
      LIN*1*VC*SKU001~
    EDI

    file_path = create_temp_edi_file(content)
    metadata = EdiScanner::MetadataExtractor.extract(file_path)

    assert_nil metadata[:external_customer_id]
  ensure
    File.unlink(file_path) if file_path && File.exist?(file_path)
  end

  def test_external_customer_id_override_with_custom_rule
    # Override default N1*BY extraction with ISA-based extraction
    metadata = EdiScanner::MetadataExtractor.extract(
      fixture_path('standard_832.edi'),
      { external_customer_id: { segment: 'ISA', index: 8 } }
    )

    # Should use custom rule (ISA index 8) instead of default N1*BY
    assert_equal 'RECEIVER', metadata[:external_customer_id].strip
  end

  def test_is_832_false_for_non_832
    content = <<~EDI
      ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       *231013*1200*U*00401*000000001*0*P*>~
      GS*SC*SENDER*RECEIVER*20231013*1200*1*X*004010~
      ST*850*0001~
      BCT*PC~
      LIN*1*VC*SKU001~
    EDI

    file_path = create_temp_edi_file(content)
    metadata = EdiScanner::MetadataExtractor.extract(file_path)

    refute metadata[:is_832]
    assert_equal 'PC', metadata[:catalog_type]
  ensure
    File.unlink(file_path) if file_path && File.exist?(file_path)
  end

  def test_custom_rule_index_extraction
    metadata = EdiScanner::MetadataExtractor.extract(
      fixture_path('standard_832.edi'),
      { receiver: { segment: 'ISA', index: 8 } }
    )

    assert_equal 'RECEIVER', metadata[:receiver].strip
  end

  def test_custom_rule_with_qualifier
    # N1*BY*PHARMACY INC*91*987654321 in the fixture
    metadata = EdiScanner::MetadataExtractor.extract(
      fixture_path('standard_832.edi'),
      { buyer_id: { segment: 'N1', index: 4, qualifier: { index: 1, value: 'BY' } } }
    )

    assert_equal '987654321', metadata[:buyer_id]
  end

  def test_custom_rule_after_qualifier
    # N1*VN*ACME WHOLESALER*91*123456789 in the fixture
    metadata = EdiScanner::MetadataExtractor.extract(
      fixture_path('standard_832.edi'),
      { vendor_qualifier: { segment: 'N1', after_qualifier: '91' } }
    )

    assert_equal '123456789', metadata[:vendor_qualifier]
  end

  def test_custom_rule_with_proc
    metadata = EdiScanner::MetadataExtractor.extract(
      fixture_path('standard_832.edi'),
      {
        custom_date: lambda { |segment_id, elements, _raw|
          return elements[2] if segment_id == 'DTM' && elements[1] == '007'

          nil
        }
      }
    )

    assert_equal '20231013', metadata[:custom_date]
  end

  def test_custom_rule_with_transform
    metadata = EdiScanner::MetadataExtractor.extract(
      fixture_path('standard_832.edi'),
      {
        receiver_stripped: {
          segment: 'ISA',
          index: 8,
          transform: ->(v) { v.strip.downcase }
        }
      }
    )

    assert_equal 'receiver', metadata[:receiver_stripped]
  end

  def test_stops_at_item_segment
    # The extractor should stop before processing LIN segments
    content = <<~EDI
      ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       *231013*1200*U*00401*000000001*0*P*>~
      ST*832*0001~
      BCT*PC~
      LIN*1*VC*SKU001~
      N1*BY*BUYER*91*AFTER_LIN~
    EDI

    file_path = create_temp_edi_file(content)
    metadata = EdiScanner::MetadataExtractor.extract(
      file_path,
      { buyer_id: { segment: 'N1', index: 4, qualifier: { index: 1, value: 'BY' } } }
    )

    # Should not find buyer_id because it's after LIN
    assert_nil metadata[:buyer_id]
  ensure
    File.unlink(file_path) if file_path && File.exist?(file_path)
  end

  def test_scan_through_item_allows_rules_after_lin
    content = <<~EDI
      ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       *231013*1200*U*00401*000000001*0*P*>~
      ST*832*0001~
      BCT*PC~
      LIN*1*VC*SKU001~
      N1*BY*BUYER*91*AFTER_LIN~
    EDI

    file_path = create_temp_edi_file(content)
    metadata = EdiScanner::MetadataExtractor.extract(
      file_path,
      { buyer_id: { segment: 'N1', index: 4, qualifier: { index: 1, value: 'BY' } } },
      scan_through_item: true,
      max_items: 1
    )

    assert_equal 'AFTER_LIN', metadata[:buyer_id]
  ensure
    File.unlink(file_path) if file_path && File.exist?(file_path)
  end

  def test_scan_through_item_allows_pid_custom_rule
    content = <<~EDI
      ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       *231013*1200*U*00401*000000001*0*P*>~
      ST*832*0001~
      BCT*PC~
      LIN*1*VC*SKU001~
      PID*F*RX****RX_NAME~
    EDI

    file_path = create_temp_edi_file(content)
    metadata = EdiScanner::MetadataExtractor.extract(
      file_path,
      { catalog_type: { segment: 'PID', index: 2 } },
      scan_through_item: true,
      max_items: 1
    )

    assert_equal 'RX', metadata[:catalog_type]
  ensure
    File.unlink(file_path) if file_path && File.exist?(file_path)
  end

  def test_scan_through_item_allows_pid_after_qualifier_rule
    content = <<~EDI
      ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       *231013*1200*U*00401*000000001*0*P*>~
      ST*832*0001~
      BCT*PC~
      LIN*1*VC*SKU001~
      PID*F*RX****RX_NAME~
    EDI

    file_path = create_temp_edi_file(content)
    metadata = EdiScanner::MetadataExtractor.extract(
      file_path,
      { catalog_type: { segment: 'PID', after_qualifier: 'F' } },
      scan_through_item: true,
      max_items: 1
    )

    assert_equal 'RX', metadata[:catalog_type]
  ensure
    File.unlink(file_path) if file_path && File.exist?(file_path)
  end

  def test_custom_item_segment
    content = <<~EDI
      ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       *231013*1200*U*00401*000000001*0*P*>~
      ST*832*0001~
      BCT*PC~
      CUSTOM*START~
      N1*BY*BUYER*91*BUYER_ID~
    EDI

    file_path = create_temp_edi_file(content)

    # With default LIN item segment, should find buyer_id
    metadata = EdiScanner::MetadataExtractor.extract(
      file_path,
      { buyer_id: { segment: 'N1', index: 4, qualifier: { index: 1, value: 'BY' } } }
    )
    assert_equal 'BUYER_ID', metadata[:buyer_id]

    # With CUSTOM item segment, should stop before N1
    metadata = EdiScanner::MetadataExtractor.extract(
      file_path,
      { buyer_id: { segment: 'N1', index: 4, qualifier: { index: 1, value: 'BY' } } },
      item_segment: 'CUSTOM'
    )
    assert_nil metadata[:buyer_id]
  ensure
    File.unlink(file_path) if file_path && File.exist?(file_path)
  end

  def test_multiple_custom_rules
    metadata = EdiScanner::MetadataExtractor.extract(
      fixture_path('standard_832.edi'),
      {
        vendor_id: { segment: 'N1', index: 4, qualifier: { index: 1, value: 'VN' } },
        buyer_id: { segment: 'N1', index: 4, qualifier: { index: 1, value: 'BY' } },
        dtm_date: { segment: 'DTM', index: 2 }
      }
    )

    assert_equal '123456789', metadata[:vendor_id]
    assert_equal '987654321', metadata[:buyer_id]
    assert_equal '20231013', metadata[:dtm_date]
  end

  def test_missing_custom_field_returns_nil
    metadata = EdiScanner::MetadataExtractor.extract(
      fixture_path('standard_832.edi'),
      { nonexistent: { segment: 'XXX', index: 1 } }
    )

    assert_nil metadata[:nonexistent]
  end

  def test_nil_custom_rules
    metadata = EdiScanner::MetadataExtractor.extract(
      fixture_path('standard_832.edi'),
      nil
    )

    assert metadata[:is_832]
    assert_equal 'PC', metadata[:catalog_type]
  end

  def test_empty_custom_rules
    metadata = EdiScanner::MetadataExtractor.extract(
      fixture_path('standard_832.edi'),
      {}
    )

    assert metadata[:is_832]
    assert_equal 'PC', metadata[:catalog_type]
  end

  # Test convenience method on main module
  def test_edi_scanner_extract_metadata
    metadata = EdiScanner.extract_metadata(fixture_path('standard_832.edi'))

    assert metadata[:is_832]
    assert_equal 'PC', metadata[:catalog_type]
  end

  def test_edi_scanner_extract_metadata_with_custom_rules
    metadata = EdiScanner.extract_metadata(
      fixture_path('standard_832.edi'),
      { receiver: { segment: 'ISA', index: 8 } }
    )

    assert metadata[:is_832]
    assert_equal 'RECEIVER', metadata[:receiver].strip
  end

  def test_catalog_type_nil_when_bct_missing
    content = <<~EDI
      ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       *231013*1200*U*00401*000000001*0*P*>~
      ST*832*0001~
      LIN*1*VC*SKU001~
    EDI

    file_path = create_temp_edi_file(content)
    metadata = EdiScanner::MetadataExtractor.extract(file_path)

    assert metadata[:is_832]
    assert_nil metadata[:catalog_type]
  ensure
    File.unlink(file_path) if file_path && File.exist?(file_path)
  end

  def test_handles_empty_element_values
    content = <<~EDI
      ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       *231013*1200*U*00401*000000001*0*P*>~
      ST*832*0001~
      BCT**~
      N1*BY**91*~
      LIN*1*VC*SKU001~
    EDI

    file_path = create_temp_edi_file(content)
    metadata = EdiScanner::MetadataExtractor.extract(
      file_path,
      { buyer_id: { segment: 'N1', index: 4, qualifier: { index: 1, value: 'BY' } } }
    )

    # Empty catalog_type is nil
    assert_nil metadata[:catalog_type]
    # Empty buyer_id is nil
    assert_nil metadata[:buyer_id]
  ensure
    File.unlink(file_path) if file_path && File.exist?(file_path)
  end
end
