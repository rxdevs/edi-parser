# frozen_string_literal: true

module EdiScanner
  # Core streaming parser
  # Processes EDI files line by line with immediate extraction
  #
  class Engine
    class ItemState # :nodoc:
      attr_accessor :item, :errors, :collect_buffers, :missing_value_candidates,
                    :qualifier_miss_candidates, :segment_line_candidates,
                    :item_start_info, :invalid_fields

      def initialize(definition:, item: {}, errors: [], item_start_info: nil)
        @item = item
        @errors = errors
        @collect_buffers = initialize_collect_buffers(definition)
        @missing_value_candidates = {}
        @qualifier_miss_candidates = {}
        @segment_line_candidates = {}
        @item_start_info = item_start_info
        @invalid_fields = {}
      end

      private

      def initialize_collect_buffers(definition)
        buffers = {}
        definition.fields.each do |field|
          buffers[field.name] = [] if field.collect
        end
        buffers
      end
    end

    SegmentContext = Data.define(:segment_id, :elements, :raw_segment, :line_number) # :nodoc:
    private_constant :ItemState, :SegmentContext

    def initialize(file_path, definition, options = {})
      @file_path = file_path
      @definition = definition
      @options = options
      @encoding = options[:encoding] || Defaults::ENCODING
      @skip_duplicates = options[:skip_duplicates] || false
      @fail_fast_required = options[:fail_fast_required] || false
      @fail_fast_fields = Array(options[:fail_fast_fields]).map(&:to_sym)
      @fail_fast_required_scope = (options[:fail_fast_required_scope] || :all).to_sym
      @enhance_items = options[:enhance_items] || false
      @enhance_errors_as_hash = options.key?(:enhance_errors_as_hash) ? options[:enhance_errors_as_hash] : true
      @required_fields = @definition.fields.select(&:required).map(&:name)
    end

    # Parse entire file and return Result
    #
    # @return [Result]
    #
    def parse
      items = []
      all_errors = []

      each do |item|
        items << item
        all_errors.concat(item[:_errors]) if item[:_errors]&.any?
      end

      Result.new(items: items, errors: all_errors)
    end

    # Stream items one at a time
    #
    # @yield [Hash] Each parsed item
    # @return [Enumerator] If no block given
    #
    def each(&)
      return enum_for(:each) unless block_given?

      stream_items(&)
    end

    private

    def stream_items
      state = nil
      line_number = 0
      seen_skus = @skip_duplicates ? {} : nil
      skip_until_next_item = false

      File.foreach(@file_path, @definition.segment_separator, encoding: @encoding) do |raw_segment|
        line_number += 1
        segment = clean_segment(raw_segment)
        next if segment.empty?

        elements = segment.split(@definition.element_separator)
        segment_id = elements[0]
        next if segment_id.nil? || segment_id.empty?

        if skip_until_next_item
          next unless segment_id == @definition.item_segment

          skip_until_next_item = false
        end

        # Check for item boundary
        if segment_id == @definition.item_segment
          # Emit previous item if exists
          if state
            finalize_item(state)
            yield state.item if should_emit_item?(state.item, seen_skus)
          end

          # Start new item
          state = ItemState.new(
            definition: @definition,
            item: {},
            errors: [],
            item_start_info: { line_number: line_number, raw_segment: segment }
          )
        end

        # Skip if no current item (haven't seen first LIN yet)
        next unless state

        state.segment_line_candidates[segment_id] ||= { line_number: line_number, raw_segment: segment }

        # Extract fields for this segment type (O(1) lookup)
        context = SegmentContext.new(
          segment_id: segment_id,
          elements: elements,
          raw_segment: segment,
          line_number: line_number
        )

        fail_fast_triggered = extract_fields_from_segment(
          context, state
        )

        if fail_fast_triggered
          finalize_item(state)
          yield state.item if should_emit_item?(state.item, seen_skus)
          state = nil
          skip_until_next_item = true
        end
      end

      # Emit final item
      return unless state

      finalize_item(state)
      yield state.item if should_emit_item?(state.item, seen_skus)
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
      # Remove trailing segment separator if present
      segment.chomp!(@definition.segment_separator)
      segment
    end

    def extract_fields_from_segment(context, state)
      fields = @definition.fields_for_segment(context.segment_id)
      return false if fields.empty?

      fields.each do |field|
        has_value = field_has_value?(field, state)
        missing_current = !has_value

        if !missing_current && !field.collect
          state.qualifier_miss_candidates.delete(field.name)
          next
        end

        if field.qualifier && !field.matches_qualifier?(context.elements)
          unless has_value
            state.qualifier_miss_candidates[field.name] ||= {
              line_number: context.line_number,
              raw_segment: context.raw_segment,
              segment_type: context.segment_id,
              qualifier: field.qualifier
            }
          end
          next
        end

        state.qualifier_miss_candidates.delete(field.name)

        result = field.extract_with_context(context.elements)

        if missing_value?(result.value)
          return true if process_missing_extraction(field, result, context, state, missing_current)
        elsif process_successful_extraction(field, result, context, state, missing_current)
          return true
        end
      end

      false
    end

    def process_missing_extraction(field, result, context, state, missing_current)
      if field.error_on_blank && result.status == :blank
        state.errors << build_optional_blank_error(field, context.raw_segment, context.line_number,
                                                   context.segment_id)
      end

      handle_missing_value(field, result, context, state) if missing_current

      should_fail_fast?(field, context.segment_id, missing_current)
    end

    def process_successful_extraction(field, result, context, state, missing_current)
      validation_error = field.validate_raw(result.raw_value, context.elements)
      if validation_error
        state.errors << build_validation_error(field, validation_error, context.raw_segment,
                                               context.line_number, context.segment_id)
        state.invalid_fields[field.name] = true if missing_current
        state.missing_value_candidates.delete(field.name) if missing_current
        return should_fail_fast?(field, context.segment_id, missing_current)
      end

      assign_field_value(field, result.value, state)
      false
    end

    def assign_field_value(field, value, state)
      if field.collect
        state.collect_buffers[field.name] ||= []
        state.collect_buffers[field.name] << value
      else
        state.item[field.name] = value unless state.item.key?(field.name)
      end

      state.missing_value_candidates.delete(field.name) unless missing_value?(value)
    end

    def missing_value?(value)
      value.nil? || (value.respond_to?(:empty?) && value.empty?)
    end

    def field_has_value?(field, state)
      return state.item.key?(field.name) unless field.collect

      buffer = state.collect_buffers[field.name]
      buffer && !buffer.empty?
    end

    def should_fail_fast?(field, segment_id, missing_current)
      return false unless missing_current
      return true if @fail_fast_fields.include?(field.name)
      return false unless @fail_fast_required && field.required

      case @fail_fast_required_scope
      when :item_segment
        segment_id == @definition.item_segment
      else
        true
      end
    end

    def build_optional_blank_error(field, raw_segment, line_number, segment_type)
      ParseError.new(
        field_name: field.name,
        error_type: :missing_value,
        message: "Value missing for '#{field.name}' in #{segment_type} segment",
        line_number: line_number,
        raw_segment: raw_segment,
        segment_type: segment_type
      )
    end

    def build_validation_error(field, message, raw_segment, line_number, segment_type)
      ParseError.new(
        field_name: field.name,
        error_type: :invalid_format,
        message: message,
        line_number: line_number,
        raw_segment: raw_segment,
        segment_type: segment_type
      )
    end

    def enhance_item!(item, errors)
      return unless @enhance_items

      required_missing = required_fields_missing(item)
      item[:parsing_errors] = @enhance_errors_as_hash ? errors.map(&:to_h) : errors
      item[:parsing_status] = parsing_status(required_missing, errors)
      item[:has_errors] = !errors.empty?
      item[:required_fields_missing] = required_missing
    end

    def handle_missing_value(field, result, context, state)
      return unless field.required
      return if state.item.key?(field.name)

      # Defer missing_value error until item finalization; track first occurrence.
      state.missing_value_candidates[field.name] ||= {
        line_number: context.line_number,
        raw_segment: context.raw_segment,
        segment_type: context.segment_id,
        reason: result.status,
        qualifier: field.after_qualifier
      }
    end

    def finalize_item(state)
      apply_collected_values(state)
      apply_defaults_and_check_required(state)
      state.item[:_errors] = state.errors if state.errors.any?
      enhance_item!(state.item, state.errors)
    end

    def apply_collected_values(state)
      state.collect_buffers.each do |name, values|
        state.item[name] = values
      end
    end

    def apply_defaults_and_check_required(state)
      @definition.fields.each do |field|
        next if state.item.key?(field.name)
        # Skip fields that already have a validation error (avoid duplicate missing error)
        next if state.invalid_fields[field.name]

        missing_info = field.required ? state.missing_value_candidates[field.name] : nil
        qualifier_miss_info = field.required ? state.qualifier_miss_candidates[field.name] : nil
        segment_info = field.required ? missing_segment_info(field, state) : nil

        if !field.default.nil?
          state.errors << build_missing_value_error(field, missing_info) if missing_info
          state.item[field.name] = field.default
        elsif field.required
          state.errors << build_field_error(field, missing_info, qualifier_miss_info, segment_info)
        end
      end
    end

    def build_field_error(field, missing_info, qualifier_miss_info, segment_info)
      return build_missing_value_error(field, missing_info) if missing_info
      return build_qualifier_not_found_error(field, qualifier_miss_info) if qualifier_miss_info

      build_missing_segment_error(field, segment_info)
    end

    def build_missing_value_error(field, info)
      error_type = info[:reason] == :qualifier_not_found ? :qualifier_not_found : :missing_value
      message = if info[:reason] == :qualifier_not_found
                  "Qualifier '#{info[:qualifier]}' not found in #{info[:segment_type]} segment"
                else
                  "Required field '#{field.name}' not found in #{info[:segment_type]} segment"
                end

      ParseError.new(
        field_name: field.name,
        error_type: error_type,
        message: message,
        line_number: info[:line_number],
        raw_segment: info[:raw_segment],
        segment_type: info[:segment_type]
      )
    end

    def build_missing_segment_error(field, info)
      ParseError.new(
        field_name: field.name,
        error_type: :missing_segment,
        message: "Required field '#{field.name}' (#{field.segment}) not found",
        line_number: info[:line_number],
        raw_segment: info[:raw_segment],
        segment_type: field.segment
      )
    end

    def build_qualifier_not_found_error(field, info)
      qualifier_desc = if info[:qualifier].is_a?(Hash)
                         index = info[:qualifier][:index]
                         value = info[:qualifier][:value]
                         "index #{index} value #{value.inspect}"
                       else
                         info[:qualifier].inspect
                       end

      ParseError.new(
        field_name: field.name,
        error_type: :qualifier_not_found,
        message: "Qualifier #{qualifier_desc} not found in #{info[:segment_type]} segment",
        line_number: info[:line_number],
        raw_segment: info[:raw_segment],
        segment_type: info[:segment_type]
      )
    end

    def missing_segment_info(field, state)
      state.segment_line_candidates[field.segment] || state.item_start_info || {}
    end

    def should_emit_item?(item, seen_skus)
      return true unless @skip_duplicates && seen_skus

      # Find SKU field (look for field named :sku or first required field)
      sku_value = item[:sku]
      return true if sku_value.nil?

      if seen_skus.key?(sku_value)
        false
      else
        seen_skus[sku_value] = true
        true
      end
    end

    def required_fields_missing(item)
      @required_fields.select do |field_name|
        value = item[field_name]
        value.nil? || (value.respond_to?(:empty?) && value.empty?)
      end
    end

    def parsing_status(required_missing, errors)
      return :failed if required_missing.any?
      return :success if errors.empty?

      :partial
    end
  end
end
