# frozen_string_literal: true

module EdiScanner
  module Base
    # One segment. segment[1] is the value after the segment ID, or nil when it is blank.
    Segment = Data.define(:elements, :line_number) do
      def id
        elements.first
      end

      def [](index)
        value = elements[index]
        value unless value.nil? || value.empty?
      end
    end

    # The segments from one ST up to its SE. The SE itself is not included.
    Transaction = Data.define(:position, :segments, :errors) do
      def type
        segments.first[1]
      end

      def control_number
        segments.first[2]
      end
    end

    # Splits a file into transactions and checks that every ISA, GS and ST is closed correctly.
    class Envelope
      CLOSED_BY = { 'ISA' => 'IEA', 'GS' => 'GE', 'ST' => 'SE' }.freeze
      LEVELS = CLOSED_BY.keys.freeze
      SEGMENT_ID = /\A[A-Z][A-Z0-9]{1,2}\z/
      CONTROL_NUMBER_INDEX = { 'ISA' => 13, 'GS' => 6, 'ST' => 2 }.freeze
      COUNT_ERRORS = {
        'ISA' => :group_count_mismatch, 'GS' => :document_count_mismatch, 'ST' => :segment_count_mismatch
      }.freeze

      # Problems with the file itself. Complete once each_transaction has finished.
      attr_reader :errors

      def initialize(file_path, document_type)
        @file_path = file_path
        @document_type = document_type
        @errors = []
        @open = {}
        @counts = Hash.new(0)
        @found = []
        @position = 0
      end

      # Yields each transaction as soon as it ends, so only one is in memory at a time.
      def each_transaction(&block)
        @on_end = block

        each_segment do |segment|
          if CLOSED_BY.key?(segment.id)
            start(segment)
          elsif CLOSED_BY.value?(segment.id)
            finish(CLOSED_BY.key(segment.id), segment)
          elsif @open.key?('ST')
            add_to_transaction(segment)
          elsif @open.empty?
            report_outside(segment)
          end
        end

        report_unclosed(LEVELS)
        (LEVELS - @found).each { |level| report_missing(level, @errors) }
      end

      private

      # Invalid bytes become U+FFFD, so a damaged number can't pass for a good one.
      def each_segment
        detected = Sniffer.detect(@file_path)
        ending = detected[:segment_separator] || Defaults::SEGMENT_SEPARATOR
        separator = detected[:element_separator] || Defaults::ELEMENT_SEPARATOR

        File.foreach(@file_path, ending, mode: 'rb').with_index(1) do |raw, line_number|
          elements = raw.chomp(ending).split(separator, -1)
          elements.map! { |element| element.force_encoding(Encoding::UTF_8).scrub.strip }
          yield Segment.new(elements: elements, line_number: line_number) unless elements.all?(&:empty?)
        end
      end

      def start(segment)
        level = segment.id
        depth = LEVELS.index(level)
        report_unclosed(LEVELS.drop(depth))
        check_parent(LEVELS[depth - 1], segment) if depth.positive?

        @counts[level] = 0
        @open[level] = segment
        @found |= [level]
        start_transaction(segment) if level == 'ST'
      end

      def check_parent(parent, segment)
        @counts[parent] += 1
        return if @open.key?(parent)

        @found |= [parent]
        report_missing(parent, @errors, segment.line_number)
      end

      def start_transaction(segment)
        @position += 1
        @counts['ST'] = 1
        @transaction = Transaction.new(position: @position, segments: [segment], errors: [])
      end

      # Another type's segments are counted but not kept, because a catalog can be very large.
      def add_to_transaction(segment)
        @counts['ST'] += 1
        report_unreadable_id(segment) unless segment.id.match?(SEGMENT_ID)
        @transaction.segments << segment if @transaction.type == @document_type
      end

      def finish(level, closing)
        report_unclosed(LEVELS.drop(LEVELS.index(level) + 1))

        opening = @open[level]
        unless opening
          @found |= [level]
          return report_missing(level, @errors, closing.line_number)
        end

        check_count(level, closing)
        check_control_number(level, opening, closing)
        close(level)
      end

      def close(level)
        @open.delete(level)
        @on_end.call(@transaction) if level == 'ST'
      end

      def check_count(level, closing)
        printed = closing[1].to_i if closing[1]&.match?(/\A\d+\z/)
        actual = level == 'ST' ? @counts[level] + 1 : @counts[level]
        return if printed == actual

        errors_for(level) << ParseError.new(
          error_type: COUNT_ERRORS[level], segment_type: closing.id, line_number: closing.line_number,
          expected: printed, actual: actual,
          message: "#{closing.id} says #{printed || 'nothing readable'}, read #{actual}"
        )
      end

      def check_control_number(level, opening, closing)
        expected = opening[CONTROL_NUMBER_INDEX[level]]
        return if expected && expected == closing[2]

        errors_for(level) << ParseError.new(
          error_type: :control_number_mismatch, segment_type: closing.id, line_number: closing.line_number,
          expected: expected, actual: closing[2],
          message: "#{level} and #{closing.id} control numbers are missing or don't match"
        )
      end

      # Innermost level first, so a cut-off file reports the document before the group and the file.
      def report_unclosed(levels)
        levels.reverse_each do |level|
          next unless @open.key?(level)

          report_missing(CLOSED_BY[level], errors_for(level))
          close(level)
        end
      end

      def report_missing(segment_id, errors, line_number = nil)
        errors << ParseError.new(
          error_type: :missing_segment, segment_type: segment_id, line_number: line_number,
          message: "#{segment_id} segment not found"
        )
      end

      def report_unreadable_id(segment)
        @transaction.errors << ParseError.new(error_type: :invalid_format, line_number: segment.line_number,
                                              message: "Can't read this segment's ID, so the segment was not read")
      end

      # Such as a second file joined to this one with other separators. Reported once, at its first segment.
      def report_outside(segment)
        return if @outside_reported

        @outside_reported = true
        @errors << ParseError.new(error_type: :invalid_format, line_number: segment.line_number,
                                  message: 'Content outside an ISA and its IEA was not read')
      end

      def errors_for(level)
        level == 'ST' ? @transaction.errors : @errors
      end
    end
  end
end
