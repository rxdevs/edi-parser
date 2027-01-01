# frozen_string_literal: true

module EdiScanner
  # Extracts file-level metadata from EDI files
  #
  # Provides built-in extraction of standard metadata (is_832, catalog_type, external_customer_id)
  # with support for custom vendor-specific metadata rules.
  #
  # Built-in fields:
  # - is_832: Boolean, true if ST*832 found
  # - catalog_type: String from BCT segment
  # - external_customer_id: String from N1*BY segment (index 4) - can be overridden
  #
  # @example Simple usage - built-in metadata only
  #   metadata = EdiScanner::MetadataExtractor.extract('file.edi')
  #   # => { is_832: true, catalog_type: "PC", external_customer_id: "987654321" }
  #
  # @example Override external_customer_id extraction (ISA-based for some vendors)
  #   metadata = EdiScanner::MetadataExtractor.extract('file.edi', {
  #     external_customer_id: { segment: 'ISA', index: 8 }
  #   })
  #   # => { is_832: true, catalog_type: "PC", external_customer_id: "16172" }
  #
  # @example Fully custom extraction via proc
  #   metadata = EdiScanner::MetadataExtractor.extract('file.edi', {
  #     external_customer_id: ->(segment_id, elements, raw_line) {
  #       return elements[8]&.strip if segment_id == 'ISA'
  #       nil
  #     }
  #   })
  #
  class MetadataExtractor
    # Built-in metadata fields that are always extracted
    BUILTIN_FIELDS = %i[is_832 catalog_type external_customer_id].freeze

    # Default item segment that triggers early termination
    DEFAULT_ITEM_SEGMENT = 'LIN'

    # Default extraction rule for external_customer_id (N1*BY segment, index 4)
    DEFAULT_EXTERNAL_CUSTOMER_ID_RULE = {
      segment: 'N1',
      index: 4,
      qualifier: { index: 1, value: 'BY' }
    }.freeze

    class << self
      # Extract metadata from an EDI file
      #
      # @param file_path [String] Path to the EDI file
      # @param custom_rules [Hash] Custom extraction rules (field_name => rule)
      # @param options [Hash] Extraction options
      # @option options [String] :item_segment Override item boundary segment (default: "LIN")
      # @option options [String] :encoding File encoding (default: "UTF-8")
      # @option options [Boolean] :scan_through_item Continue scanning after first item segment
      # @option options [Integer] :max_items Stop after scanning this many item segments
      #   (default: 1 if scan_through_item)
      # @option options [Integer] :max_segments Stop after scanning this many segments
      # @return [Hash] Extracted metadata
      #
      def extract(file_path, custom_rules = {}, options = {})
        new(file_path, custom_rules, options).extract
      end
    end

    def initialize(file_path, custom_rules = {}, options = {})
      @file_path = file_path
      @custom_rules = custom_rules || {}
      @options = options
      @item_segment = options[:item_segment] || DEFAULT_ITEM_SEGMENT
      @encoding = options[:encoding] || Defaults::ENCODING
      @scan_through_item = options[:scan_through_item] || false
      @max_segments = options[:max_segments]
      @max_items = if options.key?(:max_items)
                     options[:max_items]
                   elsif @scan_through_item
                     1
                   end

      # Detect separators
      detected = Sniffer.detect(file_path)
      @element_separator = options[:element_separator] || detected[:element_separator] || Defaults::ELEMENT_SEPARATOR
      @segment_separator = options[:segment_separator] || detected[:segment_separator] || Defaults::SEGMENT_SEPARATOR
    end

    def extract
      @metadata = initialize_metadata
      @pending_custom = @custom_rules.keys.dup

      segment_count = 0
      items_seen = 0

      File.foreach(@file_path, @segment_separator, encoding: @encoding) do |raw_segment|
        segment = clean_segment(raw_segment)
        next if segment.empty?

        elements = segment.split(@element_separator)
        segment_id = elements[0]
        next if segment_id.nil? || segment_id.empty?

        segment_count += 1

        if segment_id == @item_segment
          items_seen += 1
          break unless @scan_through_item
          break if @max_items && items_seen > @max_items
        end

        # Extract built-in metadata
        extract_builtin(segment_id, elements)

        # Extract custom metadata
        extract_custom(segment_id, elements, segment)

        # Early termination if all metadata found
        break if all_metadata_found?

        break if @max_segments && segment_count >= @max_segments
      end

      @metadata
    end

    private

    def initialize_metadata
      result = {}
      # Built-in fields start as nil/false
      result[:is_832] = false
      result[:catalog_type] = nil
      result[:external_customer_id] = nil

      # Custom fields start as nil
      @custom_rules.each_key do |name|
        result[name] = nil
      end

      result
    end

    def clean_segment(raw_segment)
      segment = raw_segment.to_s
      # Keep valid UTF-8 text such as a micro sign; drop only bytes that are not valid UTF-8.
      segment = if [Encoding::BINARY, Encoding::UTF_8].include?(segment.encoding)
                  String.new(segment, encoding: Encoding::UTF_8).scrub('')
                else
                  segment.encode('UTF-8', invalid: :replace, undef: :replace, replace: '')
                end
      segment.strip!
      segment.chomp!(@segment_separator)
      segment
    end

    def extract_builtin(segment_id, elements)
      case segment_id
      when 'ST'
        # ST*832*0001 - Transaction set identifier
        @metadata[:is_832] = (elements[1] == '832')
      when 'BCT'
        # BCT*PC*... - Beginning segment for catalog
        # Catalog type is typically the second element
        @metadata[:catalog_type] = elements[1] if elements[1] && !elements[1].empty?
      when 'N1'
        # N1*BY*name*91*id - Buyer identification (default source for external_customer_id)
        # Only extract if not already set and not overridden by custom rule
        extract_external_customer_id(elements) if @metadata[:external_customer_id].nil? &&
                                                  !@custom_rules.key?(:external_customer_id)
      end
    end

    def extract_external_customer_id(elements)
      # Check if this is an N1*BY segment
      return unless elements[1] == 'BY'

      # Extract ID from index 4 if present and non-empty
      value = elements[4]
      @metadata[:external_customer_id] = value if value && !value.empty?
    end

    def extract_custom(segment_id, elements, raw_segment)
      @pending_custom.delete_if do |field_name|
        rule = @custom_rules[field_name]
        value = apply_rule(rule, segment_id, elements, raw_segment)

        if value
          @metadata[field_name] = value
          true # Remove from pending
        else
          false # Keep in pending
        end
      end
    end

    def apply_rule(rule, segment_id, elements, raw_segment)
      case rule
      when Proc
        rule.call(segment_id, elements, raw_segment)
      when Hash
        apply_hash_rule(rule, segment_id, elements)
      end
    end

    def apply_hash_rule(rule, segment_id, elements)
      # Check segment match
      return nil unless rule[:segment] == segment_id

      # Check qualifier if specified
      if rule[:qualifier]
        qual_index = rule[:qualifier][:index]
        qual_value = rule[:qualifier][:value]
        actual = elements[qual_index]
        return nil if actual.nil?

        matches = case qual_value
                  when Array
                    qual_value.include?(actual)
                  when Regexp
                    actual.match?(qual_value)
                  else
                    actual == qual_value
                  end
        return nil unless matches
      end

      # Extract by index or after_qualifier
      value = if rule[:index]
                elements[rule[:index]]
              elsif rule[:after_qualifier]
                extract_after_qualifier(elements, rule[:after_qualifier])
              end

      # Return nil for empty values
      return nil if value.nil? || value.empty?

      # Apply transform if specified
      value = rule[:transform].call(value) if rule[:transform]

      value
    end

    def extract_after_qualifier(elements, qualifier)
      qual_index = elements.index(qualifier)
      return nil if qual_index.nil?

      next_index = qual_index + 1
      return nil if next_index >= elements.length

      elements[next_index]
    end

    def all_metadata_found?
      # We scan until item_segment (LIN) to ensure we catch all header metadata
      # including N1*BY for external_customer_id which comes after ST/BCT
      # Early termination is not worth the complexity - header is small
      false
    end
  end
end
