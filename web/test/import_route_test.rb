# frozen_string_literal: true

require_relative 'test_helper'

# HTTP-level tests for the POST /import route — the actual AC11/AC12 deliverable.
#
# These drive the REAL Roda app + ERB views through Rack::MockRequest (part of the
# `rack` gem — no rack-test dependency). Run under plain `ruby`, which has minitest
# and resolves roda/rack/erubi/tilt via RubyGems:
#
#   ruby web/test/import_route_test.rb
#
# (Not `bundle exec` — minitest isn't in web/Gemfile.) If roda can't be loaded at
# all, the tests skip rather than crash, keeping the pure sanitizer/integration
# tests runnable on their own.
APP_LOADABLE =
  begin
    require 'roda'
    require 'rack/mock'
    require_relative '../app'
    true
  rescue LoadError
    false
  end

class ImportRouteTest < Minitest::Test
  include WebTestHelper

  BOUNDARY = '----ediimportboundary42'

  ISA = 'ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       ' \
        '*231013*1200*U*00401*000000001*0*P*>'

  # N1*BY carries DEFAULTCUST (the gem's built-in default source); N1*ST carries
  # CUSTOMCUST (what our pasted custom rule targets). Distinct values so the render
  # proves which rule drove external_customer_id.
  EDI = ([
    ISA,
    'GS*SC*SENDER*RECEIVER*20231013*1200*1*X*004010',
    'ST*832*0001',
    'BCT*PC*00',
    'N1*BY*BUYER INC*91*DEFAULTCUST',
    'N1*ST*SHIPTO LLC*91*CUSTOMCUST',
    'LIN*1*VC*SKU001*N4*00093012345',
    'PID*F*RX*VP*ABC*Aspirin 100mg',
    'CTP**NET*12.50',
    'REF*Q1*a*b*PRXO001',
    'LIN*2*VC*SKU002*N4*00093067890',
    'PID*F*RX*VP*DEF*Ibuprofen 200mg',
    'CTP**NET*8.25',
    'REF*Q1*a*b*PRXO002'
  ].join('~') + '~').freeze

  CONFIG_JSON = <<~JSON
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

  def setup
    skip 'roda not available; run: ruby web/test/import_route_test.rb' unless APP_LOADABLE

    @app = EdiDebugApp.app
  end

  def file_part(filename, content)
    "--#{BOUNDARY}\r\n" \
      "Content-Disposition: form-data; name=\"file\"; filename=\"#{filename}\"\r\n" \
      "Content-Type: application/octet-stream\r\n\r\n" \
      "#{content}\r\n"
  end

  def field_part(name, value)
    "--#{BOUNDARY}\r\nContent-Disposition: form-data; name=\"#{name}\"\r\n\r\n#{value}\r\n"
  end

  def post_import(parts)
    body = parts.join + "--#{BOUNDARY}--\r\n"
    Rack::MockRequest.new(@app).post(
      '/import',
      input: body,
      'CONTENT_TYPE' => "multipart/form-data; boundary=#{BOUNDARY}"
    )
  end

  def test_valid_paste_renders_results_with_rule_driven_metadata
    res = post_import([field_part('config_json', CONFIG_JSON), file_part('downloaded.edi', EDI)])
    body = res.body

    assert_equal 200, res.status
    assert_includes body, 'Parse Results'
    assert_includes body, 'Import Config (JSON)' # mode: 'imported' label
    assert_includes body, 'SKU001'
    assert_includes body, 'SKU002'
    # Marker was stripped: prxo_code extracted its raw value, no NoMethodError.
    assert_includes body, 'PRXO001'
    # Pasted N1*ST rule drove external_customer_id (the AC11 fix)...
    assert_includes body, 'CUSTOMCUST'
    # ...instead of the gem's built-in N1*BY default.
    refute_includes body, 'DEFAULTCUST'
    # Custom metadata key renders in the generic panel.
    assert_includes body, 'Transaction Set Purpose Code'
  end

  def test_malformed_json_redirects_instead_of_500
    res = post_import([field_part('config_json', '{ not valid json ]'), file_part('x.edi', EDI)])

    assert_equal 302, res.status
    assert res.headers['Location'].to_s.end_with?('/'), 'should redirect back to /'
  end

  def test_oversized_json_redirects_instead_of_500
    oversized = "{\"fields\":{},\"pad\":\"#{'x' * 300_000}\"}"
    res = post_import([field_part('config_json', oversized), file_part('x.edi', EDI)])

    assert_equal 302, res.status
  end

  def test_missing_file_redirects
    res = post_import([field_part('config_json', CONFIG_JSON)])

    assert_equal 302, res.status
  end
end
