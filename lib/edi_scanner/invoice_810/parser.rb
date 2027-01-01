# frozen_string_literal: true

module EdiScanner
  module Invoice810
    # Reads an EDI 810 file and returns one document per invoice.
    #
    # @example
    #   result = EdiScanner::Invoice810::Parser.new.parse('invoice.edi')
    #   result.documents.each do |invoice|
    #     invoice.header[:invoice_number]
    #     invoice.items.each { |item| item[:sku] }
    #     invoice.summary[:total]
    #   end
    #
    class Parser < Base::Parser
      REPEATED = { 'SAC' => %i[charge charges], 'TXI' => %i[tax taxes] }.freeze

      def initialize
        super(DEFAULTS)
      end

      private

      def build_document(transaction)
        errors = transaction.errors
        header = blank_fields(:header)
        summary = { **blank_fields(:summary), charges: [], taxes: [] }
        items = []
        section = :header
        has_total = transaction.segments.any? { |segment| segment.id == 'TDS' }
        summary_segments = @defaults[has_total ? :summary_segments : :summary_segments_without_total]

        transaction.segments.each do |segment|
          section = next_section(segment, section, summary_segments)
          items << new_item(segment, items.size + 1, errors) if segment.id == @defaults[:item_segment]
          values = { header: header, item: items.last, summary: summary }[section]
          read_fields(section, segment, values, errors)
          # Outside the lines, a charge or tax belongs to the whole invoice.
          add_repeated(segment, section == :item ? values : summary, errors)
        end

        check_line_count(transaction, summary[:line_count], items.size, errors)
        Base::Document.new(position: transaction.position, control_number: transaction.control_number,
                           header: header, items: items, summary: summary, errors: errors)
      end

      def next_section(segment, section, summary_segments)
        return :item if segment.id == @defaults[:item_segment]
        return :summary if summary_segments.include?(segment.id)

        section
      end

      def new_item(segment, position, errors)
        codes = codes(segment)
        errors << unreadable_error(:codes, segment) if codes.flatten.any? { |text| text.include?(INVALID_BYTE) }
        { position: position, **blank_fields(:item), charges: [], taxes: [], codes: codes }
      end

      def add_repeated(segment, values, errors)
        section, list = REPEATED[segment.id]
        values[list] << read_fields(section, segment, blank_fields(section), errors) if section
      end

      def check_line_count(transaction, printed, actual, errors)
        return if printed.nil? || printed == actual

        line_number = transaction.segments.find { |segment| segment.id == 'CTT' }.line_number
        errors << ParseError.new(
          error_type: :line_count_mismatch, segment_type: 'CTT', line_number: line_number,
          expected: printed, actual: actual, message: "CTT says #{printed}, read #{actual}"
        )
      end
    end
  end
end
