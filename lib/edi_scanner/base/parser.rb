# frozen_string_literal: true

require 'bigdecimal'
require 'date'

module EdiScanner
  module Base
    # Shared by every type: reads a file's documents and the fields in them.
    # A type is a class with DEFAULTS, such as Invoice810. The design is in docs/design.md.
    class Parser
      DECIMAL = /\A[+-]?(\d+\.?\d*|\.\d+)\z/
      WHOLE_NUMBER = /\A[+-]?\d+\z/
      DATE = /\A\d{8}\z/
      DOCUMENT_TYPE = /\A\d{3}\z/
      INVALID_BYTE = "\uFFFD" # what Envelope puts in its place

      # Send only the fields that differ from the defaults. Your rule replaces the whole default rule.
      #
      # @example A vendor that puts the customer account in N1*ST
      #   EdiScanner::Invoice810.new(
      #     header: { customer_account: { segment: 'N1', index: 4, qualifier: { index: 1, value: 'ST' } } }
      #   )
      # @example Make the value yourself, from the text in the file
      #   EdiScanner::Invoice810.new(
      #     item: { ndc: { segment: 'IT1', after_qualifier: 'N4', transform: ->(text) { text unless text == 'NONE' } } }
      #   )
      # @raise [ConfigurationError] when a section, field or option is unknown, or a rule can't work
      #
      def initialize(**overrides)
        @defaults = Overrides.apply(self.class::DEFAULTS, overrides)
        @required = @defaults[:item].select { |_name, rule| rule[:required] }
        # By segment, so that a segment without a rule costs almost nothing.
        @rules = @defaults.except(*Overrides::SETTINGS).transform_values do |fields|
          fields.map { |name, rule| [name, with_lists(rule)] }.group_by { |_name, rule| rule[:segment] }
        end
        @blank = @rules.to_h { |section, _rules| [section, @defaults[section].transform_values { nil }.freeze] }
        # By the segment that starts a part. Without a level of its own, a part is one segment.
        @lists = @defaults[:lists].transform_values do |lists|
          lists.group_by { |_list, entry| @defaults.dig(:levels, entry, :starts) || @rules[entry].keys.first }
        end
      end

      # Reads the whole file and returns every document. For a large file, use each_document or each_item.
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

      # Yields each document as soon as it has been read, so only the values of one are in memory at a time.
      # With stream: true, it yields the document when its header is complete, and its items are read when you ask.
      #
      # @param file_path [String] Path to the EDI file
      # @param stream [Boolean] for a document that is itself very large
      # @yield [Base::Document, Base::StreamedDocument]
      # @return [Array<ParseError>] problems with the file itself, known only after the last document
      # @raise [WrongDocumentTypeError] when the file holds only other document types
      #
      def each_document(file_path, stream: false)
        each_transaction(file_path) do |transaction|
          next yield(build_document(transaction)) unless stream

          document = StreamedDocument.new(transaction, enum_for(:build_document, transaction))
          yield document
        ensure
          document&.close
        end
      end

      # Yields each item as soon as it has been read and keeps none, for a document that is itself very large.
      # A cut-off file or a wrong count is known only after the last item.
      #
      # @param file_path [String] Path to the EDI file
      # @yield [Hash, Hash] the item and the header of its document. An 856 also gives the item's order and box
      # @return [Array<ParseError>] every problem in the documents, then those with the file itself
      # @raise [WrongDocumentTypeError] when the file holds only other document types
      #
      def each_item(file_path)
        errors = []
        file_errors = each_transaction(file_path) do |transaction|
          errors.concat(build_document(transaction) { |*item_and_place| yield(*item_and_place) }.errors)
        end
        errors + file_errors
      end

      private

      # Yields each document of this type, and returns the problems with the file itself.
      def each_transaction(file_path)
        envelope = Envelope.new(file_path, @defaults[:first_segment])
        found = false
        other_types = []

        envelope.each_transaction do |transaction|
          if transaction.type == @defaults[:document_type]
            found = true
            yield transaction
          else
            other_types |= [transaction.type]
            envelope.errors << wrong_type_error(transaction)
          end
        end

        reject_other_types(other_types) unless found
        envelope.errors
      end

      def reject_other_types(types)
        # A type that isn't three digits means a cut-off file, not another kind of file.
        types = types.grep(DOCUMENT_TYPE)
        return if types.empty?

        raise WrongDocumentTypeError, "expected #{@defaults[:document_type]}, file has #{types.join(', ')}"
      end

      def wrong_type_error(transaction)
        ParseError.new(
          error_type: :wrong_document_type, segment_type: 'ST', line_number: transaction.opening.line_number,
          expected: @defaults[:document_type], actual: transaction.type,
          message: "Document #{transaction.position} is not an #{@defaults[:document_type]}"
        )
      end

      # Reads the header, the items and the summary. Only a type with more levels replaces this.
      def build_document(transaction, &)
        parts = { header: blank_section(:header), items: [], summary: blank_section(:summary) }
        errors = []
        count = 0
        section = :header

        transaction.segments.each do |segment|
          section = next_section(segment, readable_section(segment, section, errors))
          finish_item(parts, errors, &) unless section == :item
          next unless section

          pairs = nil
          if segment.id == @defaults[:item_segment]
            finish_item(parts, errors, &)
            pairs = read_codes(segment, errors)
            parts[:item] = { position: count += 1, **blank_section(:item), codes: pairs }
            parts[:item_line] = segment.line_number
          end
          read_fields(section, segment, parts[section], errors, pairs)
          add_to_lists(section, segment, parts, errors)
        end

        finish_item(parts, errors, &)
        check_count(:line_count, transaction, parts[:summary], count, errors)
        Document.new(position: transaction.position, control_number: transaction.control_number,
                     errors: transaction.errors + errors, **parts.slice(:header, :items, :summary))
      end

      # An item is finished when the next one or the summary starts. A block gets it, and then the document doesn't
      # keep it. parts[:place] is what the item is in besides the document, such as its order and box.
      def finish_item(parts, errors)
        item = parts.delete(:item)
        item[:errors] = errors_of(item, parts, errors) if item
        parts[:first_error] = errors.size # what is found from here on belongs to the next item
        return unless item

        place = parts[:place]
        return yield(item, parts[:header], *place) if block_given?

        [parts, *place&.compact].each { |part| part[:items] << item }
      end

      # Also reports the values that the application requires. One that can't be read has an error already.
      def errors_of(item, parts, errors)
        found = errors.drop(parts[:first_error])
        missing = @required.select do |name, rule|
          item[name].nil? && found.none? { |error| error.field_name == name && error.segment_type == rule[:segment] }
        end
        errors.concat(missing.map { |name, rule| missing_error(name, rule, parts[:item_line]) })
        errors.drop(parts[:first_error])
      end

      # An unreadable segment can be the start of an item. So nil until the next start that can be read: for the
      # lines in between, no value is better than one in the wrong place. Nothing starts after the summary.
      def readable_section(segment, section, errors)
        return section if segment.readable?

        errors << ParseError.new(
          error_type: :unread_segment, line_number: segment.line_number,
          message: "Can't read this segment's ID. Before the summary, nothing is read until the next item"
        )
        section if section == :summary
      end

      def next_section(segment, section)
        return :item if segment.id == @defaults[:item_segment]
        return :summary if @defaults[:summary_segments].include?(segment.id)

        section
      end

      def read_codes(segment, errors)
        codes = codes(segment)
        damaged = codes.any? { |pair| pair.any? { |text| text.include?(INVALID_BYTE) } }
        errors << unreadable_error(:codes, segment) if damaged
        codes
      end

      def blank_section(section)
        blank = @blank[section].dup
        @defaults[:lists][section]&.each_key { |list| blank[list] = [] }
        blank
      end

      # Adds a part that repeats, such as a charge, and fills it from the segments that its level holds.
      # Where its section has no lists, it belongs to the whole document.
      def add_to_lists(section, segment, parts, errors)
        open = (parts[:open] ||= []) # the levels that this segment can be in, the innermost last
        open.pop until open.empty? || holds?(open.last.first, segment)
        owner, values = open.last
        if owner.nil?
          owner = @lists.key?(section) ? section : :summary
          values = parts[owner]
        end

        started = @lists.dig(owner, segment.id)
        return (read_fields(owner, segment, values, errors) if open.any?) unless started

        started.each do |list, entry|
          values[list] << (part = read_fields(entry, segment, blank_section(entry), errors))
          part[:codes] = read_codes(segment, errors) if @defaults[:codes_start].key?(segment.id)
          open << [entry, part] if @defaults.dig(:levels, entry) || @lists.key?(entry) # others hold no lines
        end
      end

      def holds?(entry, segment)
        @defaults.dig(:levels, entry, :holds)&.include?(segment.id) || @lists.dig(entry, segment.id)
      end

      # An application's proc can make something else of the count, which can't be compared.
      def check_count(field, transaction, summary, actual, errors)
        printed = summary[field]
        return if !printed.is_a?(Numeric) || printed == actual

        source = @defaults[:summary][field][:segment]
        errors << ParseError.new(
          error_type: :"#{field}_mismatch", segment_type: source, line_number: transaction.first_lines[source],
          expected: printed, actual: actual, message: "#{source} says #{printed}, read #{actual}"
        )
      end

      # Fills values from one segment. The first value found for a field wins.
      def read_fields(section, segment, values, errors, pairs = nil)
        @rules[section][segment.id]&.each do |name, rule|
          next unless values[name].nil?
          next unless rule[:qualifier].all? { |index, allowed| allowed.include?(segment[index]) }

          text = rule[:index] ? segment[rule[:index]] : find_value(rule[:after_qualifier], pairs ||= codes(segment))
          next if text.nil?

          value = convert(text, rule[:type])
          next errors << unreadable_error(name, segment) if value.nil?

          values[name] = rule[:transform] ? rule[:transform].call(value.dup) : value # codes can hold it too
        rescue ArgumentError # how Date, BigDecimal and Integer say that they can't read a text
          errors << unreadable_error(name, segment)
        rescue StopIteration # to a streamed document, that would be the end of its items
          raise Error, "The transform of #{name} raised StopIteration"
        end
        values
      end

      # A rule can have one qualifier or code, or a list. Made into lists once, and not again for every segment.
      def with_lists(rule)
        conditions = [rule[:qualifier]].flatten.compact
        { **rule, after_qualifier: [rule[:after_qualifier]].flatten,
                  qualifier: conditions.map { |condition| [condition[:index], [condition[:value]].flatten] } }
      end

      def find_value(wanted, pairs)
        wanted.each do |code|
          pair = pairs.assoc(code)
          return pair.last if pair
        end
        nil
      end

      # Every code and value in a segment, such as [["VN", "12345"], ["N4", "00000000001"]].
      # Starts where the pairs start, so a unit or a value is never mistaken for a code.
      # In a segment that codes_start doesn't list, any value can be a code for the one after it.
      def codes(segment)
        start = @defaults[:codes_start][segment.id]
        pairs = start ? segment.elements.drop(start).each_slice(2) : segment.elements.each_cons(2)
        pairs.reject { |code, value| code.empty? || value.to_s.empty? }
      end

      # Returns nil when the text is not a valid value of that type. A date that doesn't exist raises.
      def convert(text, type)
        case type
        when :decimal then BigDecimal(text) if text.match?(DECIMAL)
        when :cents then BigDecimal(text) / 100 if text.match?(WHOLE_NUMBER)
        when :integer then text.to_i if text.match?(WHOLE_NUMBER)
        when :date then Date.strptime(text, '%Y%m%d') if text.match?(DATE)
        when :text then text.ascii_only? ? text : text.delete(INVALID_BYTE).strip[/.+/m] # still useful without it
        else text unless text.include?(INVALID_BYTE)
        end
      end

      def missing_error(name, rule, line_number)
        ParseError.new(
          field_name: name, error_type: :missing_value, segment_type: rule[:segment], line_number: line_number,
          message: "Can't find #{name} in #{rule[:segment]}"
        )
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
