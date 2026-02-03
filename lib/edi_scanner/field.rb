# frozen_string_literal: true

require 'date'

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
  # Date parsing:
  #    Field.new(:exp_date, segment: "DTM", index: 2, date_format: :CCYYMMDD)
  #
  # Validation:
  #    Field.new(:price, segment: "CTP", index: 3,
  #      validate: ->(raw) { raw.match?(/\A\d+(\.\d+)?\z/) || "Invalid price: #{raw}" })
  #
  class Field
    # Supported date formats for EDI
    DATE_FORMATS = {
      CCYYMMDD: '%Y%m%d',   # 20231013 (most common in EDI)
      YYYYMMDD: '%Y%m%d',   # Alias for CCYYMMDD
      YYMMDD: '%y%m%d',     # 231013
      MMDDYYYY: '%m%d%Y',   # 10132023
      MMDDYY: '%m%d%y',     # 101323
      DDMMYYYY: '%d%m%Y',   # 13102023
      DDMMYY: '%d%m%y'      # 131023
    }.freeze

    attr_reader :name, :segment, :index, :after_qualifier, :qualifier,
                :transform, :default, :required, :collect, :date_format,
                :validate, :error_on_blank

    ExtractResult = Data.define(:value, :raw_value, :status)

    # @param name [Symbol] Field name in output hash
    # @param segment [String] Segment ID to match (e.g., "LIN", "CTP")
    # @param index [Integer] Fixed position extraction (1-based element index)
    # @param after_qualifier [String] Extract element after this qualifier value
    # @param qualifier [Hash] Filter segments by qualifier { index:, value: }
    # @param transform [Proc] Transform extracted value; receives (value, elements, field)
    # @param default [Object] Default value if extraction fails
    # @param required [Boolean] Generate error if missing
    # @param collect [Boolean] Collect all matching values into array
    # @param date_format [Symbol, String] Parse as date (:CCYYMMDD, :YYMMDD, or strptime format)
    # @param validate [Proc] Optional validator for raw value; return true/nil for valid, false/String for invalid
    # @param error_on_blank [Boolean] Emit error when qualifier/index is present but value blank (even if not required)
    #
    def initialize(name, segment:, index: nil, after_qualifier: nil, qualifier: nil,
                   transform: nil, default: nil, required: false, collect: false,
                   date_format: nil, validate: nil, error_on_blank: false)
      @name = name.to_sym
      @segment = segment.to_s
      @index = index
      @after_qualifier = after_qualifier
      @qualifier = qualifier
      @transform = transform
      @default = default
      @required = required
      @collect = collect
      @date_format = date_format
      @validate = validate
      @error_on_blank = error_on_blank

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

      actual = elements[qual_index]
      return false if actual.nil?

      case qual_value
      when Array
        qual_value.include?(actual)
      when Regexp
        actual.match?(qual_value)
      else
        actual == qual_value
      end
    end

    # Extract value from segment elements
    # @param elements [Array<String>] Segment elements
    # @return [Object, nil] Extracted value or nil
    #
    def extract(elements)
      result = extract_with_context(elements)
      result.value
    end

    def extract_with_context(elements)
      raw_value, status = if index_mode?
                            extract_by_index_with_context(elements)
                          else
                            extract_by_qualifier_with_context(elements)
                          end

      return ExtractResult.new(value: nil, raw_value: raw_value, status: status) if raw_value.nil? || raw_value.empty?

      # Apply date parsing first (if configured)
      value = @date_format ? parse_date(raw_value) : raw_value

      # Then apply custom transform
      value = apply_transform(value, elements)

      ExtractResult.new(value: value, raw_value: raw_value, status: :ok)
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
        collect: @collect,
        date_format: @date_format,
        error_on_blank: @error_on_blank
      }
    end

    def validate_raw(raw_value, elements)
      return nil if @validate.nil?

      result = case @validate.arity
               when 1
                 @validate.call(raw_value)
               when 2
                 @validate.call(raw_value, elements)
               else
                 @validate.call(raw_value, elements, self)
               end

      return nil if result == true || result.nil?

      result.is_a?(String) ? result : 'Validation failed'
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

    def extract_by_index_with_context(elements)
      return [nil, :index_out_of_range] if @index >= elements.length

      value = elements[@index]
      return [value, :blank] if value.nil? || value.empty?

      [value, :ok]
    end

    def extract_by_qualifier_with_context(elements)
      qual_index = elements.index(@after_qualifier)
      return [nil, :qualifier_not_found] if qual_index.nil?

      next_index = qual_index + 1
      return [nil, :blank] if next_index >= elements.length

      value = elements[next_index]
      return [value, :blank] if value.nil? || value.empty?

      [value, :ok]
    end

    def apply_transform(value, elements)
      return value if @transform.nil?

      # Transform receives (value, elements, field) based on arity
      case @transform.arity
      when 1
        @transform.call(value)
      when 2
        @transform.call(value, elements)
      else
        @transform.call(value, elements, self)
      end
    end

    def parse_date(value)
      return value if value.nil?

      # Get strptime format string
      format_str = if @date_format.is_a?(Symbol)
                     DATE_FORMATS[@date_format] || DATE_FORMATS[@date_format.to_s.upcase.to_sym]
                   else
                     @date_format.to_s
                   end

      return value if format_str.nil?

      Date.strptime(value, format_str)
    rescue ArgumentError
      # Return original value if parsing fails (Date::Error is a subclass of ArgumentError)
      value
    end
  end
end
