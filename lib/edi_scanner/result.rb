# frozen_string_literal: true

module EdiScanner
  # Container for parsing results
  # Holds items, errors, and optional metadata
  #
  class Result
    attr_reader :items, :errors, :metadata

    def initialize(items: [], errors: [], metadata: {})
      @items = items
      @errors = errors
      @metadata = metadata
    end

    # True if no errors occurred
    def success?
      @errors.empty?
    end

    # Number of successfully parsed items
    def item_count
      @items.length
    end

    # Number of errors encountered
    def error_count
      @errors.length
    end

    # Items that have associated errors (via _errors key)
    def items_with_errors
      @items.select { |item| item[:_errors]&.any? }
    end

    # Items without errors
    def valid_items
      @items.reject { |item| item[:_errors]&.any? }
    end

    # Group errors by field name
    def errors_by_field
      @errors.group_by(&:field_name)
    end

    # Group errors by type
    def errors_by_type
      @errors.group_by(&:error_type)
    end

    def to_h
      {
        items: @items,
        errors: @errors.map(&:to_h),
        metadata: @metadata,
        item_count: item_count,
        error_count: error_count,
        success: success?
      }
    end
  end
end
