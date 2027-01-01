# frozen_string_literal: true

module EdiScanner
  # EDI 832: a vendor's price catalog. Passes the application's own field rules to the 832 engine,
  # so it has no defaults and runs none of the checks that the other types run.
  #
  # @example
  #   catalog = EdiScanner::Catalog832.new(config: { fields: { sku: { segment: 'LIN', after_qualifier: 'VC' } } })
  #   catalog.extract_metadata('catalog.edi')[:catalog_type]
  #   catalog.each_item('catalog.edi') { |item| item[:sku] }
  #
  class Catalog832
    # @param config [Hash] the same config as EdiScanner.each
    # @param options [Hash] the same options as EdiScanner.each, such as skip_duplicates: true
    def initialize(config:, **options)
      @config = config.transform_keys(&:to_sym)
      @options = options
    end

    # Yields one item at a time, because a catalog can be too large to load at once.
    # An item's problems are in item[:_errors].
    #
    # @return [Enumerator] when no block is given
    def each_item(file_path, &)
      # A block given to EdiScanner.each would configure it, so this one goes to the items.
      items = EdiScanner.each(file_path, config: @config, **@options)
      items.each(&)
    end

    # @param rules [Hash] the same rules as EdiScanner.extract_metadata
    # @return [Hash]
    def extract_metadata(file_path, rules = {})
      settings = @config.slice(:segment_separator, :element_separator, :item_segment)
      EdiScanner.extract_metadata(file_path, rules, **settings, **@options.compact)
    end
  end
end
