# frozen_string_literal: true

require 'roda'
require 'edi_scanner'
require 'json'
require 'securerandom'

class EdiDebugApp < Roda
  plugin :render, engine: 'erb', views: 'views'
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

  def build_config_from_params(params)
    config = {
      segment_separator: params['segment_separator'].to_s.empty? ? '~' : params['segment_separator'],
      element_separator: params['element_separator'].to_s.empty? ? '*' : params['element_separator'],
      item_segment: params['item_segment'].to_s.empty? ? 'LIN' : params['item_segment'],
      fields: {}
    }

    # SKU field
    if params['sku_enabled'] == 'on' && !params['sku_qualifier'].to_s.empty?
      config[:fields][:sku] = {
        segment: 'LIN',
        after_qualifier: params['sku_qualifier'],
        required: true
      }
    end

    # NDC field
    if params['ndc_enabled'] == 'on' && !params['ndc_qualifier'].to_s.empty?
      config[:fields][:ndc] = {
        segment: 'LIN',
        after_qualifier: params['ndc_qualifier'],
        required: true
      }
    end

    # UPC field
    if params['upc_enabled'] == 'on' && !params['upc_qualifier'].to_s.empty?
      config[:fields][:upc] = {
        segment: 'LIN',
        after_qualifier: params['upc_qualifier']
      }
    end

    # Name field (PID)
    if params['name_enabled'] == 'on'
      config[:fields][:name] = {
        segment: 'PID',
        index: 5
      }
    end

    # Pack size and unit (PO4)
    if params['pack_enabled'] == 'on'
      config[:fields][:pack_size] = { segment: 'PO4', index: 2 }
      config[:fields][:pack_unit] = { segment: 'PO4', index: 3 }
    end

    # Price field
    if params['price_enabled'] == 'on' && !params['price_qualifier'].to_s.empty?
      segment = params['price_segment'].to_s.empty? ? 'CTP' : params['price_segment']
      config[:fields][:price] = {
        segment: segment,
        index: 3,
        qualifier: { index: 2, value: params['price_qualifier'] },
        required: true
      }
    end

    # Expiration date
    if params['expiration_enabled'] == 'on'
      qualifier = params['date_qualifier'].to_s.empty? ? '093' : params['date_qualifier']
      config[:fields][:expiration_date] = {
        segment: 'DTM',
        index: 2,
        qualifier: { index: 1, value: qualifier }
      }
    end

    # Stock field (N9*ZZ)
    if params['stock_enabled'] == 'on'
      segment = params['stock_segment'].to_s.empty? ? 'N9' : params['stock_segment']
      qualifier = params['stock_qualifier'].to_s.empty? ? 'ZZ' : params['stock_qualifier']
      config[:fields][:stock] = {
        segment: segment,
        index: 2,
        qualifier: { index: 1, value: qualifier }
      }
    end

    config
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
