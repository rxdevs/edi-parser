# frozen_string_literal: true

module EdiScanner
  # Structured error information for parsing failures
  #
  class ParseError
    TYPES = %i[
      missing_segment
      missing_value
      qualifier_not_found
      invalid_format
      extraction_failed
    ].freeze

    attr_reader :field_name, :error_type, :message, :line_number, :raw_segment, :segment_type

    # @param field_name [Symbol] Which field failed
    # @param error_type [Symbol] One of TYPES
    # @param message [String] Human-readable description
    # @param line_number [Integer] Line in original file
    # @param raw_segment [String] Original segment text
    # @param segment_type [String] Segment ID (e.g., "CTP")
    #
    def initialize(field_name:, error_type:, message:, line_number: nil, raw_segment: nil, segment_type: nil)
      @field_name = field_name
      @error_type = error_type
      @message = message
      @line_number = line_number
      @raw_segment = raw_segment
      @segment_type = segment_type
    end

    def to_h
      {
        field: @field_name,
        type: @error_type,
        message: @message,
        line: @line_number,
        segment: @raw_segment,
        segment_type: @segment_type
      }.compact
    end

    def to_s
      parts = ["[#{@error_type}] #{@field_name}: #{@message}"]
      parts << "at line #{@line_number}" if @line_number
      parts << "(#{@segment_type})" if @segment_type
      parts.join(' ')
    end

    def inspect
      "#<EdiScanner::ParseError #{self}>"
    end
  end
end
