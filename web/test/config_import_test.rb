# frozen_string_literal: true

require_relative 'test_helper'

# Unit tests for ConfigImport.call — the pure JSON-config sanitizer.
#
# Contract: ConfigImport.call(raw_json) => [parse_config, metadata_rules]
#   - parse_config   : hash safe to pass to EdiScanner.parse(config:)  (no :metadata_rules)
#   - metadata_rules : hash safe to pass as EdiScanner.extract_metadata's 2nd arg
class ConfigImportTest < Minitest::Test
  # A realistic paste — exactly the admin's row.edi_scanner_config object.
  def full_config_json
    <<~JSON
      {
        "element_separator": "*",
        "item_segment": "LIN",
        "fields": {
          "sku":  { "segment": "LIN", "after_qualifier": "VC", "required": true },
          "ndc":  { "segment": "LIN", "after_qualifier": "N4", "required": true },
          "price": { "segment": "CTP", "index": 3, "qualifier": { "index": 2, "value": "NET" }, "required": true },
          "prxo_code": { "segment": "REF", "qualifier": { "index": 1, "value": "Q1" }, "index": 4, "transform": "__ruby_transform__" }
        },
        "metadata_rules": {
          "transaction_set_purpose_code": { "segment": "BCT", "index": 2 },
          "external_customer_id": { "segment": "N1", "index": 4, "qualifier": { "index": 1, "value": "BY" } }
        }
      }
    JSON
  end

  def test_valid_config_splits_into_parse_config_and_metadata_rules
    parse_config, metadata_rules = ConfigImport.call(full_config_json)

    # Parse config carries separators/item_segment/fields with SYMBOL keys...
    assert_equal '*', parse_config[:element_separator]
    assert_equal 'LIN', parse_config[:item_segment]
    assert_equal %i[sku ndc price prxo_code], parse_config[:fields].keys

    # ...and never carries metadata_rules into the parse config.
    refute parse_config.key?(:metadata_rules), 'metadata_rules must not leak into parse config'

    # Field internals are deep-symbolized and preserved.
    assert_equal({ segment: 'LIN', after_qualifier: 'VC', required: true }, parse_config[:fields][:sku])
    assert_equal({ segment: 'CTP', index: 3, qualifier: { index: 2, value: 'NET' }, required: true },
                 parse_config[:fields][:price])

    # Metadata rules returned separately, deep-symbolized.
    assert_equal({ segment: 'BCT', index: 2 }, metadata_rules[:transaction_set_purpose_code])
    assert_equal({ segment: 'N1', index: 4, qualifier: { index: 1, value: 'BY' } },
                 metadata_rules[:external_customer_id])
  end

  def test_nested_transform_marker_stripped_from_field
    parse_config, = ConfigImport.call(full_config_json)
    prxo = parse_config[:fields][:prxo_code]

    # Field is kept, with its non-transform keys intact...
    assert_equal 'REF', prxo[:segment]
    assert_equal 4, prxo[:index]
    assert_equal({ index: 1, value: 'Q1' }, prxo[:qualifier])

    # ...but the marker transform is stripped, so the gem never sees a String transform.
    refute prxo.key?(:transform), 'transform marker must be dropped from field'
    refute_includes prxo.values, ConfigImport::MARKER
  end

  def test_bare_marker_metadata_rule_dropped
    json = <<~JSON
      {
        "fields": { "sku": { "segment": "LIN", "after_qualifier": "VC" } },
        "metadata_rules": { "external_customer_id": "__ruby_transform__" }
      }
    JSON

    _parse_config, metadata_rules = ConfigImport.call(json)

    # A whole-Proc rule is unreplayable; drop it so the gem's built-in default runs instead.
    refute metadata_rules.key?(:external_customer_id),
           'bare-marker metadata rule must be dropped, not passed to the gem'
    assert_empty metadata_rules
  end

  def test_nested_transform_marker_stripped_from_metadata_rule
    json = <<~JSON
      {
        "metadata_rules": {
          "external_customer_id": { "segment": "N1", "index": 4, "transform": "__ruby_transform__" }
        }
      }
    JSON

    _parse_config, metadata_rules = ConfigImport.call(json)
    rule = metadata_rules[:external_customer_id]

    assert_equal({ segment: 'N1', index: 4 }, rule)
    refute rule.key?(:transform), 'nested transform marker must be stripped from metadata rule'
  end

  def test_unknown_top_level_key_ignored
    json = <<~JSON
      {
        "id": 42,
        "name": "Cencora Secondary",
        "parser_engine": "secondary",
        "config_type": "vendor",
        "element_separator": "*",
        "fields": { "sku": { "segment": "LIN", "after_qualifier": "VC" } }
      }
    JSON

    parse_config, = ConfigImport.call(json)

    # Only whitelisted top-level keys survive.
    assert_equal '*', parse_config[:element_separator]
    assert parse_config.key?(:fields)
    refute parse_config.key?(:id)
    refute parse_config.key?(:name)
    refute parse_config.key?(:parser_engine)
    refute parse_config.key?(:config_type)
  end

  def test_unknown_per_field_key_filtered
    json = <<~JSON
      {
        "fields": {
          "sku": { "segment": "LIN", "after_qualifier": "VC", "bogus_key": "boom", "parser_type": "primary" }
        }
      }
    JSON

    parse_config, = ConfigImport.call(json)
    sku = parse_config[:fields][:sku]

    # Stray keys are filtered so add_field(**opts) never raises ArgumentError on unknown kwargs.
    assert_equal({ segment: 'LIN', after_qualifier: 'VC' }, sku)
    refute sku.key?(:bogus_key)
    refute sku.key?(:parser_type)
  end

  def test_malformed_json_raises_config_error
    error = assert_raises(ConfigImport::Error) { ConfigImport.call('{ not valid json ]') }
    assert_match(/invalid config json/i, error.message)
  end

  def test_empty_input_raises_config_error
    assert_raises(ConfigImport::Error) { ConfigImport.call('') }
    assert_raises(ConfigImport::Error) { ConfigImport.call(nil) }
  end

  def test_oversized_input_raises_config_error
    oversized = "{\"fields\":{}, \"pad\":\"#{'x' * ConfigImport::MAX_BYTES}\"}"
    assert_operator oversized.bytesize, :>, ConfigImport::MAX_BYTES

    error = assert_raises(ConfigImport::Error) { ConfigImport.call(oversized) }
    assert_match(/too large|large/i, error.message)
  end

  def test_non_object_json_raises_config_error
    # Pasting a JSON array/scalar instead of an object must fail cleanly, not 500.
    assert_raises(ConfigImport::Error) { ConfigImport.call('[1, 2, 3]') }
    assert_raises(ConfigImport::Error) { ConfigImport.call('"just a string"') }
  end

  def test_unwraps_edi_scanner_config_when_whole_row_pasted
    json = <<~JSON
      {
        "id": 7,
        "edi_scanner_config": {
          "element_separator": "*",
          "fields": { "sku": { "segment": "LIN", "after_qualifier": "VC" } },
          "metadata_rules": { "transaction_set_purpose_code": { "segment": "BCT", "index": 2 } }
        }
      }
    JSON

    parse_config, metadata_rules = ConfigImport.call(json)

    assert_equal '*', parse_config[:element_separator]
    assert_equal %i[sku], parse_config[:fields].keys
    assert_equal({ segment: 'BCT', index: 2 }, metadata_rules[:transaction_set_purpose_code])
  end
end
