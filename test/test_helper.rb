# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path('../lib', __dir__)
require 'edi_scanner'
require 'minitest/autorun'

module TestHelper
  FIXTURES_PATH = File.expand_path('fixtures', __dir__)

  def fixture_path(filename)
    File.join(FIXTURES_PATH, filename)
  end

  def create_temp_edi_file(content)
    require 'tempfile'
    file = Tempfile.new(['test', '.edi'])
    file.write(content)
    file.close
    file.path
  end
end
