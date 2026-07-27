# frozen_string_literal: true

require_relative 'test_helper'
require 'edi_scanner'

# Integration test: prove a realistic pasted config, once sanitized, actually
# drives the real gem the way the /import route wires it up:
#
#   parse_config, metadata_rules = ConfigImport.call(json)
#   EdiScanner.parse(path, config: parse_config)
#   EdiScanner.extract_metadata(path, metadata_rules)
#
# This is the end-to-end proof behind AC11/AC12 that a unit test of the pure
# sanitizer can't give: stripped markers don't crash parse, unknown field keys
# don't raise, and pasted metadata_rules override the gem's built-in defaults.
class ImportIntegrationTest < Minitest::Test
  include WebTestHelper

  # Valid ISA (reused from test/fixtures/standard_832.edi) so the sniffer detects * / ~.
  ISA = 'ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       ' \
        '*231013*1200*U*00401*000000001*0*P*>'

  # Header carries TWO buyer-ish names: N1*BY (what the gem's built-in default
  # extracts) and N1*ST (what our custom rule extracts). Different values so we
  # can prove which rule actually drove external_customer_id.
  def edi_content
    segments = [
      ISA,
      'GS*SC*SENDER*RECEIVER*20231013*1200*1*X*004010',
      'ST*832*0001',
      'BCT*PC*00',                         # catalog_type=PC (built-in), tspc=00 (custom, index 2)
      'N1*BY*BUYER INC*91*DEFAULTCUST',    # gem default would read DEFAULTCUST from here
      'N1*ST*SHIPTO LLC*91*CUSTOMCUST',    # pasted custom rule reads CUSTOMCUST from here
      'LIN*1*VC*SKU001*N4*00093012345',
      'PID*F*RX*VP*ABC*Aspirin 100mg',
      'CTP**NET*12.50',
      'REF*Q1*a*b*PRXO001',
      'LIN*2*VC*SKU002*N4*00093067890',
      'PID*F*RX*VP*DEF*Ibuprofen 200mg',
      'CTP**NET*8.25',
      'REF*Q1*a*b*PRXO002'
    ]
    "#{segments.join('~')}~"
  end

  # A realistic paste: nested transform marker (prxo_code), an unknown per-field
  # key (name.bogus_extra_key), a pure-custom metadata field (tspc), and a custom
  # external_customer_id rule that differs from the gem default.
  def config_json
    <<~JSON
      {
        "id": 99,
        "name": "Test Vendor Secondary",
        "parser_engine": "secondary",
        "element_separator": "*",
        "item_segment": "LIN",
        "fields": {
          "sku":  { "segment": "LIN", "after_qualifier": "VC", "required": true },
          "ndc":  { "segment": "LIN", "after_qualifier": "N4", "required": true },
          "price": { "segment": "CTP", "index": 3, "qualifier": { "index": 2, "value": "NET" }, "required": true },
          "name": { "segment": "PID", "index": 5, "bogus_extra_key": "should_be_dropped" },
          "prxo_code": { "segment": "REF", "qualifier": { "index": 1, "value": "Q1" }, "index": 4, "transform": "__ruby_transform__" }
        },
        "metadata_rules": {
          "transaction_set_purpose_code": { "segment": "BCT", "index": 2 },
          "external_customer_id": { "segment": "N1", "index": 4, "qualifier": { "index": 1, "value": "ST" } }
        }
      }
    JSON
  end

  def test_sanitized_config_parses_items_through_the_real_gem
    path = create_temp_edi_file(edi_content)
    parse_config, = ConfigImport.call(config_json)

    result = EdiScanner.parse(path, config: parse_config)

    assert_empty result.errors, "unexpected parse errors: #{result.errors.map(&:message)}"
    assert_equal 2, result.items.size

    first = result.items.first
    assert_equal 'SKU001', first[:sku]
    assert_equal '00093012345', first[:ndc]
    assert_equal '12.50', first[:price]
    assert_equal 'Aspirin 100mg', first[:name]
    # Marker was stripped, so prxo_code extracts its raw value with no transform, no crash.
    assert_equal 'PRXO001', first[:prxo_code]
  end

  def test_pasted_metadata_rules_drive_extraction_over_gem_defaults
    path = create_temp_edi_file(edi_content)
    _parse_config, metadata_rules = ConfigImport.call(config_json)

    metadata = EdiScanner.extract_metadata(path, metadata_rules)

    assert metadata[:is_832], 'ST*832 should mark file as 832'
    assert_equal 'PC', metadata[:catalog_type]
    # Pure-custom rule flows through and appears keyed by its own name.
    assert_equal '00', metadata[:transaction_set_purpose_code]
    # The crux of AC11: the pasted N1*ST rule drives external_customer_id,
    # NOT the gem's built-in N1*BY default.
    assert_equal 'CUSTOMCUST', metadata[:external_customer_id]
  end

  def test_without_rules_gem_falls_back_to_builtin_default
    # Characterizes the pre-change behavior the transparency fix corrects: with no
    # rules the gem's built-in N1*BY default wins and the custom field is absent.
    path = create_temp_edi_file(edi_content)

    metadata = EdiScanner.extract_metadata(path)

    assert_equal 'DEFAULTCUST', metadata[:external_customer_id]
    refute metadata.key?(:transaction_set_purpose_code)
  end
end
