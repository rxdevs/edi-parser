# frozen_string_literal: true

module EdiScanner
  module Base
    # One segment. segment[1] is the value after the segment ID, or nil when it is blank.
    class Segment
      attr_reader :id, :elements, :line_number

      def initialize(elements, line_number)
        @id = elements.first
        @elements = elements
        @line_number = line_number
        freeze
      end

      def readable?
        id.match?(Envelope::SEGMENT_ID)
      end

      def [](index)
        value = elements[index]
        value unless value.nil? || value.empty?
      end
    end

    # One ST up to its SE. The SE itself is not included.
    # segments reads them from the file one at a time and keeps none, so it can be read only once.
    # first_lines has the line number where each kind of segment was first seen.
    Transaction = Data.define(:position, :opening, :segments, :first_lines, :errors) do
      def type
        opening[1]
      end

      def control_number
        opening[2]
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

      # In bytes. In real files the longest has a few hundred, so a longer one means a damaged separator.
      LONGEST_SEGMENT = 100_000

      # Problems with the file itself. Complete once each_transaction has finished.
      attr_reader :errors

      def initialize(file_path, first_segment)
        @file_path = file_path
        @first_segment = first_segment
        @errors = []
        @open = {}
        @counts = Hash.new(0)
        @position = 0
      end

      # Yields each transaction when its ST is read. Its other segments are read when the block asks for them.
      def each_transaction
        detected = Sniffer.detect(@file_path)
        @ending = detected[:segment_separator] || Defaults::SEGMENT_SEPARATOR
        @separator = detected[:element_separator] || Defaults::ELEMENT_SEPARATOR

        File.open(@file_path, 'rb') do |file|
          @file = file
          while (segment = next_segment)
            read_outside_transaction(segment)
            next unless @open.key?('ST')

            yield @transaction
            @transaction.segments.count if @open.key?('ST') # reads past a type that the block left unread
          end
        end

        report_unclosed(LEVELS)
        report_missing('ST', @errors) if @position.zero?
      end

      private

      # Invalid bytes become U+FFFD, so a damaged number can't pass for a good one.
      def next_segment
        return @read_ahead.tap { @read_ahead = nil } if @read_ahead

        while (raw = @file.gets(@ending, LONGEST_SEGMENT))
          return skip_long_segment if raw.bytesize >= LONGEST_SEGMENT && !raw.end_with?(@ending)

          raw.chomp!(@ending)
          elements = if raw.ascii_only? # no invalid bytes, so the whole segment can become UTF-8 before it is split
                       raw.force_encoding(Encoding::UTF_8).split(@separator, -1).each(&:strip!)
                     else
                       raw.split(@separator, -1).each { |element| element.force_encoding(Encoding::UTF_8).scrub!.strip! }
                     end
          return Segment.new(elements, @file.lineno) unless elements.all?(&:empty?)
        end
      end

      # Keeps nothing of it, not even its ID. So it is reported like any other segment that can't be read.
      def skip_long_segment
        nil while @file.gets(@ending, LONGEST_SEGMENT)&.end_with?(@ending) == false
        Segment.new([''], @file.lineno)
      end

      def read_outside_transaction(segment)
        return report_outside(segment) unless CLOSED_BY.key?(segment.id) || CLOSED_BY.value?(segment.id)

        @outside_reported = false
        CLOSED_BY.key?(segment.id) ? start(segment) : finish(CLOSED_BY.key(segment.id), segment)
      end

      def each_segment_of_transaction
        # The ISA, GS and ST, because a header field can be in them. Copies, because the next document gets them too.
        @open.each_value { |segment| yield Segment.new(segment.elements.map(&:dup), segment.line_number) }
        while (segment = next_segment)
          break if CLOSED_BY.key?(segment.id) || CLOSED_BY.value?(segment.id)
          # A second one starts another document, perhaps another customer's, and the lines between the two are lost.
          break if segment.id == @first_segment && @transaction.first_lines.key?(segment.id)

          @counts['ST'] += 1
          @transaction.first_lines[segment.id] ||= segment.line_number
          yield segment
        end
        return finish('ST', segment) if segment&.id == 'SE'

        @read_ahead = segment # the file goes on, but this transaction was cut off
        report_unclosed(['ST'])
      end

      def start(segment)
        level = segment.id
        depth = LEVELS.index(level)
        report_unclosed(LEVELS.drop(depth))
        check_parent(LEVELS[depth - 1], segment) if depth.positive?

        @counts[level] = 0
        @open[level] = segment
        start_transaction(segment) if level == 'ST'
      end

      def check_parent(parent, segment)
        @counts[parent] += 1
        report_missing(parent, @errors, segment.line_number) unless @open.key?(parent)
      end

      def start_transaction(segment)
        @position += 1
        @counts['ST'] = 1
        @transaction = Transaction.new(position: @position, opening: segment, errors: [],
                                       segments: enum_for(:each_segment_of_transaction),
                                       first_lines: { 'ST' => segment.line_number })
      end

      def finish(level, closing)
        report_unclosed(LEVELS.drop(LEVELS.index(level) + 1))

        opening = @open[level]
        return report_missing(level, @errors, closing.line_number) unless opening

        check_count(level, closing)
        check_control_number(level, opening, closing)
        @open.delete(level)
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
          @open.delete(level)
        end
      end

      def report_missing(segment_id, errors, line_number = nil)
        errors << ParseError.new(
          error_type: :missing_segment, segment_type: segment_id, line_number: line_number,
          message: "#{segment_id} segment not found"
        )
      end

      # Such as a document without its ST, or a second file joined to this one with other separators.
      # Reported once for each place, at its first segment. The standard allows a TA1 there.
      def report_outside(segment)
        return if @outside_reported || segment.id == 'TA1'

        @outside_reported = true
        @errors << ParseError.new(error_type: :unread_segment, line_number: segment.line_number,
                                  message: 'Content outside a document was not read')
      end

      def errors_for(level)
        level == 'ST' ? @transaction.errors : @errors
      end
    end
  end
end
