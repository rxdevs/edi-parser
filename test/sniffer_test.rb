# frozen_string_literal: true

require 'test_helper'

class SnifferTest < Minitest::Test
  include TestHelper

  def test_detects_standard_separators
    result = EdiScanner::Sniffer.detect(fixture_path('standard_832.edi'))

    assert_equal '*', result[:element_separator]
    assert_equal '~', result[:segment_separator]
  end

  def test_detects_custom_separators
    content = "ISA|00|          |00|          |ZZ|SENDER         |ZZ|RECEIVER       |231013|1200|U|00401|000000001|0|P|>^\n"
    path = create_temp_edi_file(content)

    result = EdiScanner::Sniffer.detect(path)

    assert_equal '|', result[:element_separator]
    assert_equal '^', result[:segment_separator]
  ensure
    File.unlink(path) if path && File.exist?(path)
  end

  def test_returns_nil_for_short_file
    path = create_temp_edi_file('ISA*00*')

    result = EdiScanner::Sniffer.detect(path)

    assert_nil result[:element_separator]
    assert_nil result[:segment_separator]
  ensure
    File.unlink(path) if path && File.exist?(path)
  end

  def test_handles_missing_file
    result = EdiScanner::Sniffer.detect('/nonexistent/file.edi')

    assert_nil result[:element_separator]
    assert_nil result[:segment_separator]
    assert result[:error]
  end
end
