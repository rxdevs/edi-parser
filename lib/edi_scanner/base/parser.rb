# frozen_string_literal: true

require 'bigdecimal'
require 'date'

module EdiScanner
  module Base
    # Shared by the document parsers: reads a file's documents and the fields in a segment.
    # Each parser builds its own documents in build_document.
    class Parser
      DECIMAL = /\A[+-]?(\d+\.?\d*|\.\d+)\z/
      WHOLE_NUMBER = /\A[+-]?\d+\z/
      DATE = /\A\d{8}\z/
      DOCUMENT_TYPE = /\A\d{3}\z/
      INVALID_BYTE = "\uFFFD" # what Envelope puts in its place

      def initialize(defaults)
        @defaults = defaults
      end

      # Reads the whole file and returns every document. For a large file, use each_document.
      #
      # @param file_path [String] Path to the EDI file
      # @return [Base::Result]
      # @raise [WrongDocumentTypeError] when the file holds only other document types
      #
      def parse(file_path)
        documents = []
        errors = each_document(file_path) { |document| documents << document }
        Result.new(documents: documents, errors: errors)
      end

      # Yields each document as soon as it has been read, so only one is in memory at a time.
      #
      # @param file_path [String] Path to the EDI file
      # @yield [Base::Document]
      # @return [Array<ParseError>] problems with the file itself, known only after the last document
      # @raise [WrongDocumentTypeError] when the file holds only other document types
      #
      def each_document(file_path)
        envelope = Envelope.new(file_path, @defaults[:document_type])
        found = false
        other_types = []

        envelope.each_transaction do |transaction|
          if transaction.type == @defaults[:document_type]
            found = true
            yield build_document(transaction)
          else
            other_types |= [transaction.type]
            envelope.errors << wrong_type_error(transaction)
          end
        end

        reject_other_types(other_types) unless found
        envelope.errors
      end

      private

      def reject_other_types(types)
        # A type that isn't three digits means a cut-off file, not another kind of file.
        types = types.grep(DOCUMENT_TYPE)
        return if types.empty?

        raise WrongDocumentTypeError, "expected #{@defaults[:document_type]}, file has #{types.join(', ')}"
      end

      def wrong_type_error(transaction)
        ParseError.new(
          error_type: :wrong_document_type, segment_type: 'ST', line_number: transaction.segments.first.line_number,
          expected: @defaults[:document_type], actual: transaction.type,
          message: "Document #{transaction.position} is not an #{@defaults[:document_type]}"
        )
      end

      def blank_fields(section)
        @defaults[section].transform_values { nil }
      end

      # Fills values from one segment. The first value found for a field wins.
      def read_fields(section, segment, values, errors)
        @defaults[section].each do |name, rule|
          next unless rule[:segment] == segment.id && values[name].nil?

          text = find_text(rule, segment)
          next if text.nil?

          values[name] = convert(text, rule[:type])
          errors << unreadable_error(name, segment) if values[name].nil?
        end
        values
      end

      def find_text(rule, segment)
        conditions = [rule[:qualifier]].flatten.compact
        return unless conditions.all? { |condition| segment[condition[:index]] == condition[:value] }
        return segment[rule[:index]] if rule[:index]

        found = codes(segment)
        [rule[:after_qualifier]].flatten.filter_map { |code| found.assoc(code)&.last }.first
      end

      # Every code and value in a segment, such as [["VN", "12345"], ["N4", "00000000001"]].
      # Starts where the pairs start, so a unit or a value is never mistaken for a code.
      def codes(segment)
        pairs = segment.elements.drop(@defaults[:codes_start].fetch(segment.id)).each_slice(2)
        pairs.reject { |code, value| code.empty? || value.to_s.empty? }
      end

      # Returns nil when the text is not a valid value of that type.
      def convert(text, type)
        case type
        when :decimal then BigDecimal(text) if text.match?(DECIMAL)
        when :cents then BigDecimal(text) / 100 if text.match?(WHOLE_NUMBER)
        when :integer then text.to_i if text.match?(WHOLE_NUMBER)
        when :date then Date.strptime(text, '%Y%m%d') if text.match?(DATE)
        when :text then text.delete(INVALID_BYTE) # a name is still useful without it
        else text unless text.include?(INVALID_BYTE)
        end
      rescue Date::Error
        nil
      end

      def unreadable_error(name, segment)
        ParseError.new(
          field_name: name, error_type: :invalid_format, segment_type: segment.id, line_number: segment.line_number,
          message: "Can't read #{name} in #{segment.id}"
        )
      end
    end
  end
end
