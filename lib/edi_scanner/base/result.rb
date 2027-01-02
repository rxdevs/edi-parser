# frozen_string_literal: true

module EdiScanner
  module Base
    # What a parser returns for one file.
    # errors holds problems with the file itself; each document has its own errors.
    Result = Data.define(:documents, :errors) do
      def success?
        errors.empty? && documents.all?(&:success?)
      end
    end

    # One document in a file, such as one invoice.
    # position counts every document in the file from 1, including broken ones.
    Document = Data.define(:position, :control_number, :header, :items, :summary, :errors) do
      def success?
        errors.empty?
      end
    end

    # One document whose items are read from the file when the application asks for them. It keeps none,
    # so they can be read only in the block that got the document.
    class StreamedDocument
      attr_reader :position, :control_number, :header

      # @param reading [Enumerator] yields each item with the header and its place, and returns the finished Document
      def initialize(transaction, reading)
        @position = transaction.position
        @control_number = transaction.control_number
        @reading = reading
        @header = reading.peek[1]
      rescue StopIteration => e # a document without items
        @finished = e.result
        @header = @finished.header
      end

      # Each item comes once. An 856 also gives the item's order and box.
      #
      # @return [Enumerator] the items that haven't been read yet
      def items
        Enumerator.new do |items|
          while (item_and_place = next_item)
            items.yield(*item_and_place)
          end
        end
      end

      # @return [Hash, nil] nil until the last item has been read
      def summary
        @finished&.summary
      end

      # @return [Array<ParseError>, nil] nil until the last item has been read
      def errors
        @finished&.errors
      end

      # Also false when the document hasn't been read to its end.
      def success?
        !@finished.nil? && @finished.success?
      end

      # Called after the block. The file goes on, so what comes next belongs to another document.
      def close
        @closed = true
      end

      private

      # A copy wouldn't know that the original is closed, and would read the items of the next document.
      def initialize_copy(_other)
        raise TypeError, "A streamed document can't be copied"
      end

      def next_item
        return if @finished
        raise Error, 'Read the items in the block that got the document' if @closed

        item, _header, *place = @reading.next
        [item, *place]
      rescue StopIteration => e
        @finished = e.result
        nil
      end
    end
  end
end
