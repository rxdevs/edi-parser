# frozen_string_literal: true

module EdiScanner
  # Auto-detect EDI file format from ISA header
  # The ISA segment is always exactly 106 characters with fixed positions
  class Sniffer
    # Detect separators from an EDI file's ISA header
    #
    # @param file_path [String] Path to the EDI file
    # @return [Hash] Detected values { element_separator:, segment_separator: }
    #
    def self.detect(file_path)
      new(file_path).detect
    end

    def initialize(file_path)
      @file_path = file_path
    end

    def detect
      header = read_isa_header
      return default_result if header.nil? || header.length < Defaults::ISA_HEADER_LENGTH

      {
        element_separator: extract_element_separator(header),
        segment_separator: extract_segment_separator(header)
      }
    rescue StandardError => e
      # If detection fails, return nil values (caller will use defaults)
      { element_separator: nil, segment_separator: nil, error: e.message }
    end

    private

    def read_isa_header
      File.open(@file_path, 'rb') do |f|
        f.read(Defaults::ISA_HEADER_LENGTH)
      end
    end

    def extract_element_separator(header)
      # Element separator is at position 3 (after "ISA")
      sep = header[Defaults::ISA_ELEMENT_SEPARATOR_POSITION]
      valid_separator?(sep) ? sep : nil
    end

    def extract_segment_separator(header)
      # Segment separator is at position 105 (end of ISA)
      sep = header[Defaults::ISA_SEGMENT_SEPARATOR_POSITION]
      valid_separator?(sep) ? sep : nil
    end

    def valid_separator?(char)
      return false if char.nil?

      # Valid separators are typically non-alphanumeric single characters
      # Common: ~ * | ^ : \n \r
      !char.match?(/[A-Za-z0-9]/)
    end

    def default_result
      { element_separator: nil, segment_separator: nil }
    end
  end
end
