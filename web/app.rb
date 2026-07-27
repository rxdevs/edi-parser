# frozen_string_literal: true

require 'roda'
require 'edi_scanner'
require 'json'
require 'securerandom'
require_relative 'config_import'

class EdiDebugApp < Roda
  # Absolute views path so templates resolve regardless of the process CWD
  # (Roda expands this at configure time; a relative 'views' only works when the
  # app is started from web/).
  plugin :render, engine: 'erb', views: File.expand_path('views', __dir__)
  plugin :public
  plugin :flash
  plugin :sessions, secret: ENV.fetch('SESSION_SECRET') { SecureRandom.hex(32) }

  route do |r|
    r.public

    r.root do
      view 'index'
    end

    # Auto-detect mode
    r.post 'analyze' do
      file = r.params['file']
      unless file && file[:tempfile]
        flash['error'] = 'Please upload an EDI file'
        r.redirect '/'
      end

      begin
        analysis = EdiScanner.analyze(file[:tempfile].path)
        metadata = EdiScanner.extract_metadata(file[:tempfile].path)

        if analysis[:suggested_config] && analysis[:suggested_config][:fields]&.any?
          result = EdiScanner.parse(file[:tempfile].path, config: analysis[:suggested_config])
          view 'results', locals: {
            result: result,
            analysis: analysis,
            metadata: metadata,
            config: analysis[:suggested_config],
            mode: 'auto',
            filename: file[:filename]
          }
        else
          flash['error'] = 'Could not auto-detect configuration. No recognizable fields found.'
          view 'index', locals: { analysis: analysis }
        end
      rescue StandardError => e
        flash['error'] = "Error analyzing file: #{e.message}"
        r.redirect '/'
      end
    end

    # Explicit config mode
    # Flow:
    #   1. Extract params['file'] → file[:tempfile].path
    #   2. build_config_from_params(r.params) → config hash
    #   3. EdiScanner.parse(path, config: config) → Result object
    #   4. If primary: apply_primary_mappings!(result.items, config)
    #   5. Render results view with all data
    r.post 'parse' do
      file = r.params['file']
      unless file && file[:tempfile]
        flash['error'] = 'Please upload an EDI file'
        r.redirect '/'
      end

      begin
        config = build_config_from_params(r.params)
        result = EdiScanner.parse(file[:tempfile].path, config: config)
        analysis = EdiScanner.analyze(file[:tempfile].path)
        metadata = EdiScanner.extract_metadata(file[:tempfile].path)

        # Apply primary parser post-processing mappings
        # Flow: result.items → apply_primary_mappings! → mutated items with mapped values
        apply_primary_mappings!(result.items, config) if config[:parser_type] == 'primary'

        view 'results', locals: {
          result: result,
          analysis: analysis,
          metadata: metadata,
          config: config,
          mode: 'explicit',
          filename: file[:filename]
        }
      rescue StandardError => e
        flash['error'] = "Error parsing file: #{e.message}"
        r.redirect '/'
      end
    end

    # Import config mode (paste a vendor's production edi_scanner_config as JSON)
    #
    # Unlike /parse (which reconstructs a config from form fields), this path applies
    # the *full* pasted config verbatim and — critically — drives metadata extraction
    # from the pasted metadata_rules, so external_customer_id / catalog_type /
    # transaction_set_purpose_code reflect the vendor's real rules instead of the
    # gem's built-in defaults.
    #
    # Flow:
    #   1. Require uploaded file
    #   2. ConfigImport.call(config_json) → [parse_config, metadata_rules]
    #      (rescue ConfigImport::Error → flash + redirect; never a 500)
    #   3. EdiScanner.parse(path, config: parse_config)
    #      EdiScanner.extract_metadata(path, metadata_rules)  ← rules drive metadata
    #   4. Render results view with mode: 'imported'
    #
    # NOTE: apply_primary_mappings! is intentionally NOT run here. The export carries
    # no parser_type, and its Ruby-transform post-processing arrives as stripped
    # markers; the pasted gem-config is authoritative and applied as-is.
    r.post 'import' do
      file = r.params['file']
      unless file && file[:tempfile]
        flash['error'] = 'Please upload an EDI file'
        r.redirect '/'
      end

      begin
        parse_config, metadata_rules = ConfigImport.call(r.params['config_json'])
      rescue ConfigImport::Error => e
        flash['error'] = e.message
        r.redirect '/'
      end

      begin
        result = EdiScanner.parse(file[:tempfile].path, config: parse_config)
        analysis = EdiScanner.analyze(file[:tempfile].path)
        metadata = EdiScanner.extract_metadata(file[:tempfile].path, metadata_rules)

        view 'results', locals: {
          result: result,
          analysis: analysis,
          metadata: metadata,
          config: parse_config,
          mode: 'imported',
          filename: file[:filename]
        }
      rescue StandardError => e
        flash['error'] = "Error parsing file: #{e.message}"
        r.redirect '/'
      end
    end

    # Download results as CSV
    r.post 'download-csv' do
      items_json = r.params['items']
      filename = r.params['filename'] || 'results'

      begin
        items = JSON.parse(items_json, symbolize_names: true)
        csv = generate_csv(items)

        response['Content-Type'] = 'text/csv'
        response['Content-Disposition'] = "attachment; filename=\"#{filename}.csv\""
        csv
      rescue StandardError => e
        flash['error'] = "Error generating CSV: #{e.message}"
        r.redirect '/'
      end
    end
  end

  private

  # Builds EdiScanner config hash from form params
  #
  # @param params [Hash] Form parameters from request
  #   - params['parser_type']           → 'primary' | 'secondary' (default: 'secondary')
  #   - params['segment_separator']     → String (default: '~')
  #   - params['element_separator']     → String (default: '*')
  #   - params['item_segment']          → String (default: 'LIN')
  #   - params['sku_enabled']           → 'on' | nil
  #   - params['sku_qualifier']         → String (e.g., 'VC')
  #   - params['ndc_enabled']           → 'on' | nil
  #   - params['ndc_qualifier']         → String (e.g., 'ND')
  #   - params['upc_enabled']           → 'on' | nil
  #   - params['upc_qualifier']         → String (e.g., 'UP')
  #   - params['name_enabled']          → 'on' | nil
  #   - params['pack_enabled']          → 'on' | nil
  #   - params['price_enabled']         → 'on' | nil
  #   - params['price_segment']         → String (default: 'CTP')
  #   - params['price_qualifier']       → String (e.g., 'INV')
  #   - params['expiration_enabled']    → 'on' | nil
  #   - params['date_qualifier']        → String (default: '093')
  #   - params['stock_enabled']         → 'on' | nil (Secondary only)
  #   - params['stock_segment']         → String (default: 'N9')
  #   - params['stock_qualifier']       → String (default: 'ZZ')
  #   - params['stock_status_enabled']  → 'on' | nil (Primary only)
  #   - params['stock_status_segment']  → String (default: 'REF')
  #   - params['stock_status_qualifier']→ String (default: 'ACC')
  #   - params['product_type_enabled']  → 'on' | nil (Primary only)
  #   - params['product_type_qualifier']→ String (default: '12')
  #
  # @return [Hash] Config hash for EdiScanner.parse
  #   {
  #     parser_type: 'primary' | 'secondary',
  #     segment_separator: String,
  #     element_separator: String,
  #     item_segment: String,
  #     fields: { field_name: { segment:, index:, ... }, ... }
  #   }
  #
  def build_config_from_params(params)
    # Step 1: Detect parser type (primary vs secondary)
    # Flow: params['parser_type'] → parser_type variable → config[:parser_type]
    parser_type = params['parser_type'].to_s
    parser_type = 'secondary' if parser_type.empty?
    is_primary = parser_type == 'primary'

    # Step 2: Build base config with separators
    # Flow: params['segment_separator'] → config[:segment_separator]
    #       params['element_separator'] → config[:element_separator]
    #       params['item_segment']      → config[:item_segment]
    config = {
      parser_type: parser_type,
      segment_separator: params['segment_separator'].to_s.empty? ? '~' : params['segment_separator'],
      element_separator: params['element_separator'].to_s.empty? ? '*' : params['element_separator'],
      item_segment: params['item_segment'].to_s.empty? ? 'LIN' : params['item_segment'],
      fields: {}
    }

    # Step 3: Add common fields (both Primary and Secondary)
    add_sku_field(config, params)
    add_ndc_field(config, params)
    add_upc_field(config, params)
    add_name_field(config, params, is_primary)
    add_pack_fields(config, params)
    add_price_field(config, params)
    add_expiration_field(config, params)

    # Step 4: Add parser-type-specific fields
    if is_primary
      add_stock_status_field(config, params)
      add_product_type_field(config, params)
    else
      add_stock_field(config, params)
    end

    config
  end

  # SKU field from LIN segment using qualifier
  # Flow: params['sku_enabled'] == 'on' && params['sku_qualifier'] present
  #       → config[:fields][:sku] = { segment: 'LIN', after_qualifier: 'VC', required: true }
  def add_sku_field(config, params)
    return unless params['sku_enabled'] == 'on' && !params['sku_qualifier'].to_s.empty?

    config[:fields][:sku] = {
      segment: 'LIN',
      after_qualifier: params['sku_qualifier'],
      required: true
    }
  end

  # NDC field from LIN segment using qualifier
  # Flow: params['ndc_enabled'] == 'on' && params['ndc_qualifier'] present
  #       → config[:fields][:ndc] = { segment: 'LIN', after_qualifier: 'ND', required: true }
  def add_ndc_field(config, params)
    return unless params['ndc_enabled'] == 'on' && !params['ndc_qualifier'].to_s.empty?

    config[:fields][:ndc] = {
      segment: 'LIN',
      after_qualifier: params['ndc_qualifier'],
      required: true
    }
  end

  # UPC field from LIN segment using qualifier
  # Flow: params['upc_enabled'] == 'on' && params['upc_qualifier'] present
  #       → config[:fields][:upc] = { segment: 'LIN', after_qualifier: 'UP' }
  def add_upc_field(config, params)
    return unless params['upc_enabled'] == 'on' && !params['upc_qualifier'].to_s.empty?

    config[:fields][:upc] = {
      segment: 'LIN',
      after_qualifier: params['upc_qualifier']
    }
  end

  # Name field from PID segment
  # Secondary: Simple index-based extraction (PID element 5)
  # Primary: Conditional extraction with OR logic:
  #   - Extract if product_code (index 2) is 'RX' or 'OTC', OR
  #   - Extract if product_description_type (index 1) is 'S'
  #
  # Flow: params['name_enabled'] == 'on'
  #       → If primary: config[:fields][:name] with transform for OR logic
  #       → If secondary: config[:fields][:name] = { segment: 'PID', index: 5 }
  def add_name_field(config, params, is_primary)
    return unless params['name_enabled'] == 'on'

    if is_primary
      # Primary parser: Extract name from PID with OR condition
      # Reference logic: %w[RX OTC].include?(product_code) || product_description_type == 'S'
      #   - product_code = elements[2]
      #   - product_description_type = elements[1]
      #   - product_description (name) = elements[5]
      #
      # Use transform that returns nil for non-matching PIDs (first match wins)
      config[:fields][:name] = {
        segment: 'PID',
        index: 5,
        collect: true,
        transform: ->(value, elements) {
          product_code = elements[2]
          product_description_type = elements[1]
          # Return value if RX/OTC code OR type 'S', otherwise nil (skip this PID)
          (%w[RX OTC].include?(product_code) || product_description_type == 'S') ? value : nil
        }
      }
    else
      # Secondary parser: Simple extraction from position 5
      config[:fields][:name] = {
        segment: 'PID',
        index: 5
      }
    end
  end

  # Pack size and unit from PO4 segment
  # Flow: params['pack_enabled'] == 'on'
  #       → config[:fields][:pack_size] = { segment: 'PO4', index: 2 }
  #       → config[:fields][:pack_unit] = { segment: 'PO4', index: 3 }
  def add_pack_fields(config, params)
    return unless params['pack_enabled'] == 'on'

    config[:fields][:pack_size] = { segment: 'PO4', index: 2 }
    config[:fields][:pack_unit] = { segment: 'PO4', index: 3 }
  end

  # Price field from CTP segment with qualifier
  # Flow: params['price_enabled'] == 'on' && params['price_qualifier'] present
  #       → config[:fields][:price] = {
  #           segment: params['price_segment'] || 'CTP',
  #           index: 3,
  #           qualifier: { index: 2, value: params['price_qualifier'] },
  #           required: true
  #         }
  def add_price_field(config, params)
    return unless params['price_enabled'] == 'on' && !params['price_qualifier'].to_s.empty?

    segment = params['price_segment'].to_s.empty? ? 'CTP' : params['price_segment']
    config[:fields][:price] = {
      segment: segment,
      index: 3,
      qualifier: { index: 2, value: params['price_qualifier'] },
      required: true
    }
  end

  # Expiration date from DTM segment with qualifier
  # Flow: params['expiration_enabled'] == 'on'
  #       → config[:fields][:expiration_date] = {
  #           segment: 'DTM',
  #           index: 2,
  #           qualifier: { index: 1, value: params['date_qualifier'] || '093' }
  #         }
  def add_expiration_field(config, params)
    return unless params['expiration_enabled'] == 'on'

    qualifier = params['date_qualifier'].to_s.empty? ? '093' : params['date_qualifier']
    config[:fields][:expiration_date] = {
      segment: 'DTM',
      index: 2,
      qualifier: { index: 1, value: qualifier }
    }
  end

  # Stock quantity from N9 segment (SECONDARY parser only)
  # Flow: params['stock_enabled'] == 'on'
  #       → config[:fields][:stock] = {
  #           segment: params['stock_segment'] || 'N9',
  #           index: 2,
  #           qualifier: { index: 1, value: params['stock_qualifier'] || 'ZZ' }
  #         }
  def add_stock_field(config, params)
    return unless params['stock_enabled'] == 'on'

    segment = params['stock_segment'].to_s.empty? ? 'N9' : params['stock_segment']
    qualifier = params['stock_qualifier'].to_s.empty? ? 'ZZ' : params['stock_qualifier']
    config[:fields][:stock] = {
      segment: segment,
      index: 2,
      qualifier: { index: 1, value: qualifier }
    }
  end

  # Stock status from REF segment (PRIMARY parser only)
  # Extracts status code: '00' = active, '07' = inactive
  # Flow: params['stock_status_enabled'] == 'on'
  #       → config[:fields][:stock_status] = {
  #           segment: params['stock_status_segment'] || 'REF',
  #           index: 2,
  #           qualifier: { index: 1, value: params['stock_status_qualifier'] || 'ACC' }
  #         }
  #
  # Post-processing mapping (in results view):
  #   '00' → 'active'
  #   '07' → 'inactive'
  def add_stock_status_field(config, params)
    return unless params['stock_status_enabled'] == 'on'

    segment = params['stock_status_segment'].to_s.empty? ? 'REF' : params['stock_status_segment']
    qualifier = params['stock_status_qualifier'].to_s.empty? ? 'ACC' : params['stock_status_qualifier']
    config[:fields][:stock_status] = {
      segment: segment,
      index: 2,
      qualifier: { index: 1, value: qualifier }
    }
  end

  # Product type from PID segment (PRIMARY parser only)
  # Extracts type code: 'B' = brand, 'G' = generic
  # Flow: params['product_type_enabled'] == 'on'
  #       → config[:fields][:product_type] = {
  #           segment: 'PID',
  #           index: 5,
  #           qualifier: { index: 2, value: params['product_type_qualifier'] || '12' }
  #         }
  #
  # Post-processing mapping (in results view):
  #   'B' → 'brand'
  #   'G' → 'generic'
  def add_product_type_field(config, params)
    return unless params['product_type_enabled'] == 'on'

    qualifier = params['product_type_qualifier'].to_s.empty? ? '12' : params['product_type_qualifier']
    config[:fields][:product_type] = {
      segment: 'PID',
      index: 5,
      qualifier: { index: 2, value: qualifier }
    }
  end

  # Apply Primary parser post-processing mappings
  # Mutates items in place to transform raw codes to mapped values
  #
  # Behavior matches reference implementation:
  #   - Unknown codes → nil (not preserved)
  #   - product_type uses symbols (:brand, :generic)
  #   - stock_status uses strings ('active', 'inactive')
  #
  # Flow:
  #   items.each do |item|
  #     item[:stock_status] '00' → 'active', '07' → 'inactive', other → nil
  #     item[:product_type] 'B'  → :brand,   'G'  → :generic,   other → nil
  #   end
  #
  # Mapping tables for Primary parser:
  #   STOCK_STATUS_MAP = { '00' => 'active', '07' => 'inactive' }
  #   PRODUCT_TYPE_MAP = { 'B' => :brand, 'G' => :generic }
  #
  # @param items [Array<Hash>] Parsed items from EdiScanner
  # @param config [Hash] Config hash with :parser_type and :fields
  # @return [void] Mutates items in place
  def apply_primary_mappings!(items, config)
    return unless config[:parser_type] == 'primary'

    # Mapping tables for Primary parser (matches reference implementation)
    # Note: product_type uses symbols, stock_status uses strings
    stock_status_map = { '00' => 'active', '07' => 'inactive' }
    product_type_map = { 'B' => :brand, 'G' => :generic }

    items.each do |item|
      # Normalize collected PID names to last-match-wins (reference behavior)
      # Use compact to filter out nil values from non-matching PIDs
      if item.key?(:name) && item[:name].is_a?(Array)
        item[:name] = item[:name].compact.last
      end

      # Map stock_status: '00' → 'active', '07' → 'inactive', unknown → nil
      # Flow: item[:stock_status] → stock_status_map lookup → mapped value or nil
      if item.key?(:stock_status)
        original = item[:stock_status].to_s
        item[:stock_status] = stock_status_map[original]  # nil if not found
      end

      # Map product_type: 'B' → :brand, 'G' → :generic, unknown → nil
      # Flow: item[:product_type] → product_type_map lookup → mapped value (symbol) or nil
      if item.key?(:product_type)
        original = item[:product_type].to_s
        item[:product_type] = product_type_map[original]  # nil if not found
      end
    end
  end

  def generate_csv(items)
    return '' if items.empty?

    headers = items.flat_map(&:keys).uniq
    lines = [headers.join(',')]

    items.each do |item|
      row = headers.map do |header|
        value = item[header].to_s
        value.include?(',') || value.include?('"') ? "\"#{value.gsub('"', '""')}\"" : value
      end
      lines << row.join(',')
    end

    lines.join("\n")
  end
end
