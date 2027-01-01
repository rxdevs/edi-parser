# frozen_string_literal: true

require_relative 'edi_scanner/version'
require_relative 'edi_scanner/defaults'
require_relative 'edi_scanner/sniffer'
require_relative 'edi_scanner/analyzer'
require_relative 'edi_scanner/field'
require_relative 'edi_scanner/definition'
require_relative 'edi_scanner/parse_error'
require_relative 'edi_scanner/result'
require_relative 'edi_scanner/engine'
require_relative 'edi_scanner/metadata_extractor'
require_relative 'edi_scanner/base/result'
require_relative 'edi_scanner/base/envelope'
require_relative 'edi_scanner/base/overrides'
require_relative 'edi_scanner/base/parser'
require_relative 'edi_scanner/invoice_810'
require_relative 'edi_scanner/acknowledgement_855'
require_relative 'edi_scanner/ship_notice_856'
require_relative 'edi_scanner/catalog_832'
require_relative 'edi_scanner/catalog_splitter'

module EdiScanner
  class Error < StandardError; end
  class ConfigurationError < Error; end
  class WrongDocumentTypeError < Error; end

  class << self
    # Parse an EDI file and return all items as an array
    #
    # @param file_path [String] Path to the EDI file
    # @param options [Hash] Parser options
    # @option options [String] :segment_separator Override segment separator
    # @option options [String] :element_separator Override element separator
    # @option options [String] :item_segment Override item boundary segment (default: "LIN")
    # @option options [Boolean] :skip_detection Skip ISA header detection
    # @option options [Boolean] :skip_duplicates Skip items with duplicate SKUs (requires :sku field)
    # @option options [Boolean] :fail_fast_required Fail fast on missing required fields
    # @option options [Symbol] :fail_fast_required_scope Scope for fail_fast_required (:all or :item_segment)
    # @option options [Array<Symbol>] :fail_fast_fields Fail fast when these fields are missing
    # @option options [Boolean] :enhance_items Add parsing_status/parsing_errors metadata to each item
    # @option options [Boolean] :enhance_errors_as_hash Format parsing_errors as hashes (default: true)
    # @option options [String] :encoding File encoding (default: "UTF-8")
    # @option options [Hash] :config Hash-based configuration (alternative to block)
    # @yield [Definition] Configuration block for defining fields (can be combined with hash config)
    # @return [Result] Parsing result with items and errors
    #
    # @example DSL-based configuration
    #   result = EdiScanner.parse("inventory.edi") do |config|
    #     config.add_field :sku, segment: "LIN", after_qualifier: "VC", required: true
    #     config.add_field :price, segment: "CTP", index: 3, qualifier: { index: 2, value: "INV" }
    #   end
    #
    # @example Hash-based configuration
    #   result = EdiScanner.parse("inventory.edi", config: {
    #     fields: {
    #       sku: { segment: 'LIN', after_qualifier: 'VC', required: true },
    #       price: { segment: 'CTP', index: 3 }
    #     }
    #   })
    #
    # @example Mixed: hash config + DSL additions
    #   result = EdiScanner.parse("inventory.edi", config: base_config) do |config|
    #     config.add_field :custom_field, segment: 'REF', index: 2
    #   end
    #
    def parse(file_path, **options, &)
      definition = build_definition(file_path, options, &)
      engine = Engine.new(file_path, definition, options)
      engine.parse
    end

    # Stream an EDI file, yielding items one at a time
    # More memory efficient for large files
    #
    # @param file_path [String] Path to the EDI file
    # @param options [Hash] Parser options (same as #parse)
    # @yield [Definition] Configuration block for defining fields
    # @return [Enumerator] Enumerator over parsed items
    #
    # @example DSL-based
    #   EdiScanner.each("large_file.edi") do |config|
    #     config.add_field :sku, segment: "LIN", after_qualifier: "VC"
    #   end.each do |item|
    #     process(item)
    #   end
    #
    # @example Hash-based
    #   EdiScanner.each("large_file.edi", config: field_config).each do |item|
    #     process(item)
    #   end
    #
    def each(file_path, **options, &)
      definition = build_definition(file_path, options, &)
      engine = Engine.new(file_path, definition, options)
      engine.each
    end

    # Read a file that can hold several 832 catalogs, such as one per customer
    #
    # @param file_path [String] Path to the EDI file
    # @yield [String] Path of a file with one catalog. It is the original path when the file has only one.
    #   Otherwise it is a temporary file, deleted when the block ends.
    #
    # @example
    #   EdiScanner.each_catalog("catalogs.edi") do |path|
    #     customer = EdiScanner.extract_metadata(path)[:external_customer_id]
    #     EdiScanner.each(path, config: field_config).each { |item| save(customer, item) }
    #   end
    #
    def each_catalog(file_path, &)
      CatalogSplitter.new(file_path).each(&)
    end

    # Detect file format from ISA header
    #
    # @param file_path [String] Path to the EDI file
    # @return [Hash] Detected separators { element_separator:, segment_separator: }
    #
    def sniff(file_path)
      Sniffer.detect(file_path)
    end

    # Analyze an EDI file to detect configuration and suggest field mappings
    #
    # @param file_path [String] Path to the EDI file
    # @return [Hash] Analysis results including:
    #   - :separators - detected element and segment separators
    #   - :segments_found - array of segment IDs present in file
    #   - :lin_qualifiers - qualifiers found in LIN segments
    #   - :ctp_qualifiers - price type qualifiers found in CTP segments
    #   - :dtm_qualifiers - date qualifiers found in DTM segments
    #   - :item_count - number of items (LIN segments) found
    #   - :suggested_config - ready-to-use config hash for EdiScanner.parse
    #
    # @example
    #   analysis = EdiScanner.analyze('inventory.edi')
    #   result = EdiScanner.parse('inventory.edi', config: analysis[:suggested_config])
    #
    def analyze(file_path)
      Analyzer.analyze(file_path)
    end

    # Extract file-level metadata from an EDI file
    #
    # Extracts header metadata (ST segment validation, BCT catalog type)
    # before parsing items. Supports custom extraction rules for vendor-specific fields.
    #
    # @param file_path [String] Path to the EDI file
    # @param custom_rules [Hash] Custom extraction rules (field_name => rule)
    # @param options [Hash] Extraction options
    # @option options [String] :item_segment Override item boundary segment (default: "LIN")
    # @option options [String] :encoding File encoding (default: "UTF-8")
    # @option options [Boolean] :scan_through_item Continue scanning after first item segment
    # @option options [Integer] :max_items Stop after scanning this many item segments (default: 1 if scan_through_item)
    # @option options [Integer] :max_segments Stop after scanning this many segments
    # @return [Hash] Extracted metadata
    #
    # @example Simple usage - built-in metadata only
    #   metadata = EdiScanner.extract_metadata('file.edi')
    #   # => { is_832: true, catalog_type: "PC" }
    #
    # @example With custom extraction rules
    #   metadata = EdiScanner.extract_metadata('file.edi', {
    #     external_customer_id: { segment: 'N1', index: 4, qualifier: { index: 1, value: 'BY' } }
    #   })
    #   # => { is_832: true, catalog_type: "PC", external_customer_id: "987654321" }
    #
    # @example Vendor-specific (ISA-based extraction)
    #   metadata = EdiScanner.extract_metadata('file.edi', {
    #     external_customer_id: { segment: 'ISA', index: 8 }
    #   })
    #
    # @example Fully custom extraction via proc
    #   metadata = EdiScanner.extract_metadata('file.edi', {
    #     external_customer_id: ->(segment_id, elements, raw_line) {
    #       return elements[8]&.strip if segment_id == 'ISA'
    #       nil
    #     }
    #   })
    #
    def extract_metadata(file_path, custom_rules = {}, **options)
      MetadataExtractor.extract(file_path, custom_rules, options)
    end

    private

    def build_definition(file_path, options)
      definition = Definition.new

      # Apply detected separators unless skipped
      unless options[:skip_detection]
        detected = Sniffer.detect(file_path)
        definition.element_separator = detected[:element_separator] if detected[:element_separator]
        definition.segment_separator = detected[:segment_separator] if detected[:segment_separator]
      end

      # Apply hash config
      definition.from_hash(options[:config]) if options[:config]

      # Apply explicit separator options (highest priority for separators)
      definition.element_separator = options[:element_separator] if options[:element_separator]
      definition.segment_separator = options[:segment_separator] if options[:segment_separator]
      definition.item_segment = options[:item_segment] if options[:item_segment]

      # Let user configure fields via DSL block (can add more fields)
      yield definition if block_given?

      # Finalize (builds field index)
      definition.finalize!

      definition
    end
  end
end
