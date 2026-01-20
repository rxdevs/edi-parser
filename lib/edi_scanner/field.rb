# frozen_string_literal: true

module EdiScanner
  # Defines a single field extraction rule
  #
  # Two extraction modes:
  # 1. Index mode: Extract value at a fixed position
  #    Field.new(:price, segment: "CTP", index: 3)
  #
  # 2. Qualifier mode: Find qualifier and extract next element
  #    Field.new(:sku, segment: "LIN", after_qualifier: "VC")
  #
  class Field
    attr_reader :name, :segment, :index, :after_qualifier, :qualifier,
                :transform, :default, :required, :collect

    # @param name [Symbol] Field name in output hash
    # @param segment [String] Segment ID to match (e.g., "LIN", "CTP")
    # @param index [Integer] Fixed position extraction (1-based element index)
    # @param after_qualifier [String] Extract element after this qualifier value
    # @param qualifier [Hash] Filter segments by qualifier { index:, value: }
    # @param transform [Proc] Transform extracted value; receives (value, elements, field)
    # @param default [Object] Default value if extraction fails
    # @param required [Boolean] Generate error if missing
    # @param collect [Boolean] Collect all matching values into array
    #
    def initialize(name, segment:, index: nil, after_qualifier: nil, qualifier: nil,
                   transform: nil, default: nil, required: false, collect: false)
      @name = name.to_sym
      @segment = segment.to_s
      @index = index
      @after_qualifier = after_qualifier
      @qualifier = qualifier
      @transform = transform
      @default = default
      @required = required
      @collect = collect

      validate!
    end

    # Check if this field uses index-based extraction
    def index_mode?
      !@index.nil?
    end

    # Check if this field uses qualifier-based extraction
    def qualifier_mode?
      !@after_qualifier.nil?
    end

    # Check if a segment matches this field's qualifier filter
    # @param elements [Array<String>] Segment elements
    # @return [Boolean]
    #
    def matches_qualifier?(elements)
      return true if @qualifier.nil?

      qual_index = @qualifier[:index]
      qual_value = @qualifier[:value]

      return false if qual_index.nil? || qual_value.nil?
      return false if elements.length <= qual_index

      elements[qual_index] == qual_value
    end

    # Extract value from segment elements
    # @param elements [Array<String>] Segment elements
    # @return [Object, nil] Extracted value or nil
    #
    def extract(elements)
      raw_value = if index_mode?
                    extract_by_index(elements)
                  else
                    extract_by_qualifier(elements)
                  end

      return nil if raw_value.nil? || raw_value.empty?

      apply_transform(raw_value, elements)
    end

    def to_h
      {
        name: @name,
        segment: @segment,
        index: @index,
        after_qualifier: @after_qualifier,
        qualifier: @qualifier,
        default: @default,
        required: @required,
        collect: @collect
      }
    end

    private

    def validate!
      raise ConfigurationError, 'Field name is required' if @name.nil?
      raise ConfigurationError, 'Field segment is required' if @segment.nil? || @segment.empty?

      if @index.nil? && @after_qualifier.nil?
        raise ConfigurationError,
              "Field '#{@name}' must have either :index or :after_qualifier"
      end

      if @index && @after_qualifier
        raise ConfigurationError,
              "Field '#{@name}' cannot have both :index and :after_qualifier"
      end

      return unless @qualifier && (!@qualifier[:index] || !@qualifier[:value])

      raise ConfigurationError,
            "Field '#{@name}' qualifier must have both :index and :value"
    end

    def extract_by_index(elements)
      return nil if @index >= elements.length

      elements[@index]
    end

    def extract_by_qualifier(elements)
      qual_index = elements.index(@after_qualifier)
      return nil if qual_index.nil?

      # Return the element after the qualifier
      next_index = qual_index + 1
      return nil if next_index >= elements.length

      elements[next_index]
    end

    def apply_transform(value, elements)
      return value if @transform.nil?

      # Transform receives (value, elements, field) for full context
      case @transform.arity
      when 1
        @transform.call(value)
      when 2
        @transform.call(value, elements)
      else
        @transform.call(value, elements, self)
      end
    end
  end
end
