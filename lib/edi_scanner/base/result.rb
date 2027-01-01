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
  end
end
