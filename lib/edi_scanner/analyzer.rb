# frozen_string_literal: true

module EdiScanner
  # Analyzes an EDI file to detect configuration and suggest field mappings
  # Scans the file to find present segments, qualifiers, and builds suggested config
  class Analyzer
    # Known LIN segment qualifiers and their field mappings
    KNOWN_LIN_QUALIFIERS = {
      'VC' => :sku,        # Vendor Catalog
      'VN' => :sku,        # Vendor Number (alternate)
      'N4' => :ndc,        # NDC
      'ND' => :ndc,        # NDC (alternate)
      'UP' => :upc,        # UPC
      'UI' => :upc,        # UPC (alternate)
      'EN' => :gtin        # EAN/GTIN
    }.freeze

    # Known CTP segment price qualifiers
    KNOWN_CTP_QUALIFIERS = {
      'NET' => :net_price,
      'AWP' => :awp_price,
      'INV' => :invoice_price,
      'MSR' => :msrp,
      'WHL' => :wholesale_price,
      'WAC' => :wac_price
    }.freeze

    # Known DTM segment date qualifiers
    KNOWN_DTM_QUALIFIERS = {
      '007' => :effective_date,
      '092' => :sale_start_date,
      '093' => :expiration_date,
      '094' => :available_date,
      '208' => :report_date
    }.freeze

    # Standard segment configurations (non-qualifier based)
    STANDARD_SEGMENTS = {
      'PID' => { field: :name, index: 5 },
      'PO4' => { fields: { pack_size: 2, pack_unit: 3 } },
      'N9' => { field: :stock, qualifier_index: 1, qualifier_value: 'ZZ', value_index: 2 }
    }.freeze

    # Analyze an EDI file and return detection results with suggested config
    #
    # @param file_path [String] Path to the EDI file
    # @return [Hash] Analysis results
    #
    def self.analyze(file_path)
      new(file_path).analyze
    end

    def initialize(file_path)
      @file_path = file_path
      @segments_found = Set.new
      @lin_qualifiers = Set.new
      @ctp_qualifiers = Set.new
      @dtm_qualifiers = Set.new
      @sample_items = []
      @item_count = 0
    end

    def analyze
      detect_separators
      scan_file
      build_result
    end

    private

    def detect_separators
      @separators = Sniffer.detect(@file_path)
      @element_sep = @separators[:element_separator] || Defaults::ELEMENT_SEPARATOR
      @segment_sep = @separators[:segment_separator] || Defaults::SEGMENT_SEPARATOR
    end

    def scan_file
      current_item = {}

      File.foreach(@file_path, @segment_sep, encoding: Defaults::ENCODING, chomp: true) do |line|
        segment = clean_segment(line)
        next if segment.empty?

        elements = segment.split(@element_sep)
        segment_id = elements[0]

        @segments_found.add(segment_id)

        case segment_id
        when 'LIN'
          # Save previous item sample
          @sample_items << current_item if current_item.any? && @sample_items.size < 3
          @item_count += 1
          current_item = {}
          extract_lin_qualifiers(elements)
        when 'CTP'
          extract_ctp_qualifiers(elements)
        when 'DTM'
          extract_dtm_qualifiers(elements)
        when 'PID'
          current_item[:name] = elements[5] if elements[5]
        when 'PO4'
          current_item[:pack_size] = elements[2] if elements[2]
        end
      end

      # Save last item sample
      @sample_items << current_item if current_item.any? && @sample_items.size < 3
    end

    def extract_lin_qualifiers(elements)
      # LIN format: LIN*seq*qual1*val1*qual2*val2...
      # Qualifiers are at odd positions (1, 3, 5...) after sequence
      (2...elements.length).step(2) do |i|
        qualifier = elements[i]
        @lin_qualifiers.add(qualifier) if qualifier && !qualifier.empty?
      end
    end

    def extract_ctp_qualifiers(elements)
      # CTP format: CTP*class*qualifier*price...
      qualifier = elements[2]
      @ctp_qualifiers.add(qualifier) if qualifier && !qualifier.empty?
    end

    def extract_dtm_qualifiers(elements)
      # DTM format: DTM*qualifier*date...
      qualifier = elements[1]
      @dtm_qualifiers.add(qualifier) if qualifier && !qualifier.empty?
    end

    def clean_segment(segment)
      segment.to_s.strip.gsub(/[\r\n]+/, '')
    end

    def build_result
      {
        separators: {
          element: @element_sep,
          segment: @segment_sep
        },
        segments_found: @segments_found.to_a.sort,
        lin_qualifiers: @lin_qualifiers.to_a.sort,
        ctp_qualifiers: @ctp_qualifiers.to_a.sort,
        dtm_qualifiers: @dtm_qualifiers.to_a.sort,
        item_count: @item_count,
        sample_items: @sample_items,
        suggested_config: build_suggested_config
      }
    end

    def build_suggested_config
      fields = {}

      # Add LIN qualifier fields (SKU, NDC, UPC, GTIN)
      add_lin_fields(fields)

      # Add standard segment fields (PID, PO4)
      add_standard_fields(fields)

      # Add price fields from CTP
      add_price_fields(fields)

      # Add date fields from DTM
      add_date_fields(fields)

      return nil if fields.empty?

      {
        segment_separator: @segment_sep,
        element_separator: @element_sep,
        item_segment: 'LIN',
        fields: fields
      }
    end

    def add_lin_fields(fields)
      # Track which field names we've already assigned
      assigned_fields = {}

      @lin_qualifiers.each do |qualifier|
        field_name = KNOWN_LIN_QUALIFIERS[qualifier]
        next unless field_name

        # Skip if we already have a field with this name (first wins)
        next if assigned_fields[field_name]

        assigned_fields[field_name] = true
        field_config = { segment: 'LIN', after_qualifier: qualifier }

        # Mark SKU as required
        field_config[:required] = true if field_name == :sku

        fields[field_name] = field_config
      end
    end

    def add_standard_fields(fields)
      STANDARD_SEGMENTS.each do |segment_id, config|
        next unless @segments_found.include?(segment_id)

        if config[:fields]
          # Multi-field segment (like PO4)
          config[:fields].each do |field_name, index|
            fields[field_name] = { segment: segment_id, index: index }
          end
        elsif config[:qualifier_index]
          # Qualified segment (like N9*ZZ)
          fields[config[:field]] = {
            segment: segment_id,
            index: config[:value_index],
            qualifier: { index: config[:qualifier_index], value: config[:qualifier_value] }
          }
        else
          # Simple indexed field (like PID)
          fields[config[:field]] = { segment: segment_id, index: config[:index] }
        end
      end
    end

    def add_price_fields(fields)
      @ctp_qualifiers.each do |qualifier|
        field_name = KNOWN_CTP_QUALIFIERS[qualifier]
        next unless field_name

        fields[field_name] = {
          segment: 'CTP',
          index: 3,
          qualifier: { index: 2, value: qualifier }
        }
      end
    end

    def add_date_fields(fields)
      @dtm_qualifiers.each do |qualifier|
        field_name = KNOWN_DTM_QUALIFIERS[qualifier]
        next unless field_name

        fields[field_name] = {
          segment: 'DTM',
          index: 2,
          qualifier: { index: 1, value: qualifier }
        }
      end
    end
  end
end
