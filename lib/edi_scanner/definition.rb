# frozen_string_literal: true

module EdiScanner
  # Configuration container for parsing
  # Holds separators and field definitions with pre-indexed lookup
  #
  class Definition
    attr_accessor :segment_separator, :element_separator, :item_segment
    attr_reader :fields

    def initialize
      @segment_separator = Defaults::SEGMENT_SEPARATOR
      @element_separator = Defaults::ELEMENT_SEPARATOR
      @item_segment = Defaults::ITEM_SEGMENT
      @fields = []
      @fields_by_segment = {}
      @finalized = false
    end

    # Add a field extraction rule
    #
    # @param name [Symbol] Field name in output hash
    # @param options [Hash] Field options (see Field class)
    # @return [Field] The created field
    #
    # @example Index-based extraction
    #   config.add_field :price, segment: "CTP", index: 3
    #
    # @example Qualifier-based extraction
    #   config.add_field :sku, segment: "LIN", after_qualifier: "VC"
    #
    # @example With qualifier filter and transform
    #   config.add_field :net_price,
    #     segment: "CTP",
    #     index: 3,
    #     qualifier: { index: 2, value: "INV" },
    #     transform: ->(v) { v.to_f },
    #     required: true
    #
    def add_field(name, **)
      raise ConfigurationError, 'Cannot add fields after finalize!' if @finalized

      field = Field.new(name, **)
      @fields << field
      field
    end

    # Finalize the definition (builds segment index for O(1) lookup)
    # Called automatically before parsing
    #
    def finalize!
      return if @finalized

      @fields_by_segment = @fields.group_by(&:segment)
      @finalized = true
    end

    # Get fields for a specific segment type (O(1) lookup)
    #
    # @param segment_id [String] Segment identifier (e.g., "LIN", "CTP")
    # @return [Array<Field>] Fields that extract from this segment
    #
    def fields_for_segment(segment_id)
      finalize! unless @finalized
      @fields_by_segment[segment_id] || []
    end

    # Check if any fields are defined for a segment
    #
    def has_fields_for?(segment_id)
      finalize! unless @finalized
      @fields_by_segment.key?(segment_id)
    end

    # Get all segment types that have fields defined
    #
    def segments_with_fields
      finalize! unless @finalized
      @fields_by_segment.keys
    end

    def finalized?
      @finalized
    end

    # Load configuration from a hash (alternative to DSL)
    # Can be used inside DSL block or standalone
    #
    # @param hash [Hash] Configuration hash
    # @option hash [String] :segment_separator
    # @option hash [String] :element_separator
    # @option hash [String] :item_segment
    # @option hash [Hash] :fields Hash of field_name => field_options
    # @return [self]
    #
    # @example
    #   config.from_hash(
    #     segment_separator: '~',
    #     fields: {
    #       sku: { segment: 'LIN', after_qualifier: 'VC', required: true },
    #       price: { segment: 'CTP', index: 3 }
    #     }
    #   )
    #
    def from_hash(hash)
      hash = symbolize_keys(hash)

      # Apply separators if provided
      self.segment_separator = hash[:segment_separator] if hash[:segment_separator]
      self.element_separator = hash[:element_separator] if hash[:element_separator]
      self.item_segment = hash[:item_segment] if hash[:item_segment]

      # Add fields from hash
      if hash[:fields].is_a?(Hash)
        hash[:fields].each do |name, options|
          add_field(name, **symbolize_keys(options))
        end
      elsif hash[:fields].is_a?(Array)
        # Also support array format: [{ name: :sku, segment: 'LIN', ... }]
        hash[:fields].each do |field_hash|
          field_hash = symbolize_keys(field_hash)
          name = field_hash.delete(:name)
          add_field(name, **field_hash)
        end
      end

      self
    end

    def to_h
      {
        segment_separator: @segment_separator,
        element_separator: @element_separator,
        item_segment: @item_segment,
        fields: @fields.map(&:to_h)
      }
    end

    private

    def symbolize_keys(hash)
      return hash unless hash.is_a?(Hash)

      hash.transform_keys { |k| k.is_a?(String) ? k.to_sym : k }
          .transform_values { |v| symbolize_keys(v) }
    end
  end
end
