# frozen_string_literal: true

module EdiScanner
  # Core streaming parser
  # Processes EDI files line by line with immediate extraction
  #
  class Engine
    def initialize(file_path, definition, options = {})
      @file_path = file_path
      @definition = definition
      @options = options
      @encoding = options[:encoding] || Defaults::ENCODING
      @skip_duplicates = options[:skip_duplicates] || false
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
      current_item = nil
      current_errors = []
      collect_buffers = {} # For fields with collect: true
      missing_value_candidates = {} # field_name => { line_number:, raw_segment:, segment_type: }
      line_number = 0
      seen_skus = @skip_duplicates ? {} : nil

      File.foreach(@file_path, @definition.segment_separator, encoding: @encoding) do |raw_segment|
        line_number += 1
        segment = clean_segment(raw_segment)
        next if segment.empty?

        elements = segment.split(@definition.element_separator)
        segment_id = elements[0]
        next if segment_id.nil? || segment_id.empty?

        # Check for item boundary
        if segment_id == @definition.item_segment
          # Emit previous item if exists
          if current_item
            finalize_item(current_item, current_errors, collect_buffers, missing_value_candidates)

            yield current_item if should_emit_item?(current_item, seen_skus)
          end

          # Start new item
          current_item = {}
          current_errors = []
          collect_buffers = initialize_collect_buffers
          missing_value_candidates = {}
        end

        # Skip if no current item (haven't seen first LIN yet)
        next unless current_item

        # Extract fields for this segment type (O(1) lookup)
        extract_fields_from_segment(
          segment_id, elements, segment, line_number,
          current_item, collect_buffers, missing_value_candidates
        )
      end

      # Emit final item
      return unless current_item

      finalize_item(current_item, current_errors, collect_buffers, missing_value_candidates)
      yield current_item if should_emit_item?(current_item, seen_skus)
    end

    def clean_segment(raw_segment)
      segment = raw_segment.to_s
      # Handle encoding - convert to UTF-8 replacing invalid bytes
      unless segment.encoding == Encoding::UTF_8
        segment = segment.encode('UTF-8', invalid: :replace, undef: :replace, replace: '')
      end
      segment.strip!
      # Remove trailing segment separator if present
      segment.chomp!(@definition.segment_separator)
      segment
    end

    def extract_fields_from_segment(segment_id, elements, raw_segment, line_number,
                                    current_item, collect_buffers, missing_value_candidates)
      fields = @definition.fields_for_segment(segment_id)
      return if fields.empty?

      fields.each do |field|
        # Check qualifier filter
        next unless field.matches_qualifier?(elements)

        # Extract value
        value = field.extract(elements)

        if value.nil? || (value.respond_to?(:empty?) && value.empty?)
          handle_missing_value(field, raw_segment, line_number, segment_id,
                               current_item, missing_value_candidates)
        elsif field.collect
          # Accumulate for collect mode
          collect_buffers[field.name] ||= []
          collect_buffers[field.name] << value
        else
          # Immediate assignment (first value wins for non-collect fields)
          current_item[field.name] = value unless current_item.key?(field.name)
        end

        missing_value_candidates.delete(field.name) if !value.nil? && !(value.respond_to?(:empty?) && value.empty?)
      end
    end

    def handle_missing_value(field, raw_segment, line_number, segment_id,
                             current_item, missing_value_candidates)
      return unless field.required
      return if current_item.key?(field.name)

      # Defer missing_value error until item finalization; track first occurrence.
      missing_value_candidates[field.name] ||= {
        line_number: line_number,
        raw_segment: raw_segment,
        segment_type: segment_id
      }
    end

    def initialize_collect_buffers
      buffers = {}
      @definition.fields.each do |field|
        buffers[field.name] = [] if field.collect
      end
      buffers
    end

    def finalize_item(item, errors, collect_buffers, missing_value_candidates)
      apply_collected_values(item, collect_buffers)
      apply_defaults_and_check_required(item, errors, missing_value_candidates)
      item[:_errors] = errors if errors.any?
    end

    def apply_collected_values(item, collect_buffers)
      collect_buffers.each do |name, values|
        item[name] = values
      end
    end

    def apply_defaults_and_check_required(item, errors, missing_value_candidates)
      @definition.fields.each do |field|
        next if item.key?(field.name)

        missing_info = field.required ? missing_value_candidates[field.name] : nil

        if !field.default.nil?
          errors << build_missing_value_error(field, missing_info) if missing_info
          item[field.name] = field.default
        elsif field.required
          errors << build_field_error(field, missing_info)
        end
      end
    end

    def build_field_error(field, missing_info)
      missing_info ? build_missing_value_error(field, missing_info) : build_missing_segment_error(field)
    end

    def build_missing_value_error(field, info)
      ParseError.new(
        field_name: field.name,
        error_type: :missing_value,
        message: "Required field '#{field.name}' not found in #{info[:segment_type]} segment",
        line_number: info[:line_number],
        raw_segment: info[:raw_segment],
        segment_type: info[:segment_type]
      )
    end

    def build_missing_segment_error(field)
      ParseError.new(
        field_name: field.name,
        error_type: :missing_segment,
        message: "Required field '#{field.name}' (#{field.segment}) not found",
        segment_type: field.segment
      )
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
  end
end
