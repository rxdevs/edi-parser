# frozen_string_literal: true

module EdiScanner
  # Structured error information for parsing failures
  #
  class ParseError
    TYPES = %i[
      missing_segment
      unread_segment
      missing_value
      qualifier_not_found
      invalid_format
      extraction_failed
      line_count_mismatch
      level_count_mismatch
      segment_count_mismatch
      document_count_mismatch
      group_count_mismatch
      control_number_mismatch
      wrong_document_type
      missing_order
    ].freeze

    attr_reader :field_name, :error_type, :message, :line_number, :raw_segment, :segment_type, :expected, :actual

    # @param field_name [Symbol] Which field failed
    # @param error_type [Symbol] One of TYPES
    # @param message [String] Human-readable description
    # @param line_number [Integer] Line in original file
    # @param raw_segment [String] Original segment text
    # @param segment_type [String] Segment ID (e.g., "CTP")
    # @param expected [Object] What the file says, for a mismatch
    # @param actual [Object] What was read, for a mismatch
    #
    def initialize(error_type:, message:, field_name: nil, line_number: nil, raw_segment: nil, segment_type: nil,
                   expected: nil, actual: nil)
      @field_name = field_name
      @error_type = error_type
      @message = message
      @line_number = line_number
      @raw_segment = raw_segment
      @segment_type = segment_type
      @expected = expected
      @actual = actual
    end

    def to_h
      {
        field: @field_name,
        type: @error_type,
        message: @message,
        line: @line_number,
        segment: @raw_segment,
        segment_type: @segment_type,
        expected: @expected,
        actual: @actual
      }.compact
    end

    def to_s
      parts = ["[#{@error_type}] #{[@field_name, @message].compact.join(': ')}"]
      parts << "at line #{@line_number}" if @line_number
      parts << "(#{@segment_type})" if @segment_type
      parts.join(' ')
    end

    def inspect
      "#<EdiScanner::ParseError #{self}>"
    end
  end
end
