# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path('../lib', __dir__)
require 'edi_scanner'
require 'minitest/autorun'
require 'tempfile'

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

  # Reads a file with one made-up document for each list of segments. cut: leaves that many segments off the end.
  def parse_documents(parser, *bodies, cut: 0)
    documents = bodies.each_with_index.flat_map do |body, index|
      ["ST*#{parser.class::DEFAULTS[:document_type]}*#{index}", *body, "SE*#{body.size + 2}*#{index}"]
    end
    isa = "ISA*00*#{' ' * 10}*00*#{' ' * 10}*ZZ*#{'SENDER'.ljust(15)}*ZZ*#{'RECEIVER'.ljust(15)}*270101*1200*U*00401*000000001*0*P*>"
    segments = [isa, 'GS*XX*SENDER*RECEIVER*20270101*1200*1*X*004010', *documents, "GE*#{bodies.size}*1", 'IEA*1*000000001']

    Tempfile.create('documents', binmode: true) do |file|
      file.write(segments[...(segments.size - cut)].map { |segment| "#{segment.b}~" }.join)
      file.close
      parser.parse(file.path)
    end
  end
end
