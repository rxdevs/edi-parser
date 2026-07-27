# frozen_string_literal: true

require 'json'

# Sanitizes a pasted vendor EDI-scanner config (the admin's `row.edi_scanner_config`
# object, copied via "Copy-as-JSON") into two hashes ready for the gem:
#
#   parse_config, metadata_rules = ConfigImport.call(raw_json_string)
#
#   * parse_config   -> EdiScanner.parse(path, config: parse_config)
#   * metadata_rules -> EdiScanner.extract_metadata(path, metadata_rules)
#
# It is intentionally pure (no Roda, no file I/O) so it can be unit-tested directly.
#
# Why sanitize at all — three hard requirements the raw paste violates:
#   1. `metadata_rules` is a sibling of `fields` in the export, but the gem takes it
#      as a SEPARATE argument to extract_metadata. It must be split out, never fed
#      into EdiScanner.parse.
#   2. Ruby Procs aren't JSON-portable, so the exporter replaces every transform
#      with the literal string "__ruby_transform__". The gem calls `.call` on
#      transforms directly, so a String transform would raise NoMethodError at parse
#      time. Markers are stripped (never eval'd).
#   3. The gem's Field.new / metadata rule readers use fixed keyword args / symbol
#      keys, so unknown keys raise ArgumentError and string keys silently miss.
#      Keys are whitelisted and deep-symbolized before reaching the gem.
module ConfigImport
  MARKER    = '__ruby_transform__'
  MAX_BYTES = 262_144 # 256 KB — generous; a real config is a few KB.

  Error = Class.new(StandardError)

  # Top-level keys the gem understands for a parse config. Anything else in the
  # paste (id, name, parser_engine, config_type, ...) is silently dropped.
  # `metadata_rules` is handled separately and never appears in the parse config.
  PARSE_CONFIG_KEYS = %i[element_separator segment_separator item_segment fields].freeze

  # Per-field option keys the gem's Field.new accepts from a JSON export.
  # `transform` is deliberately excluded — it only ever arrives as a stripped marker.
  FIELD_KEYS = %i[segment index after_qualifier qualifier required collect].freeze

  # Keys a metadata extraction rule hash may carry. `transform` excluded (marker only).
  METADATA_RULE_KEYS = %i[segment index after_qualifier qualifier].freeze

  class << self
    # @param raw_json_string [String] the pasted JSON
    # @return [Array(Hash, Hash)] [parse_config, metadata_rules]
    # @raise [ConfigImport::Error] on invalid/oversized/non-object JSON
    def call(raw_json_string)
      raw = raw_json_string.to_s
      raise Error, "Config JSON is too large (#{raw.bytesize} bytes; max #{MAX_BYTES})" if raw.bytesize > MAX_BYTES

      parsed = parse_json(raw)
      raise Error, 'Config JSON must be a JSON object' unless parsed.is_a?(Hash)

      parsed = deep_symbolize(parsed)
      # Convenience: allow pasting a whole admin row that wraps the config.
      parsed = parsed[:edi_scanner_config] if parsed[:edi_scanner_config].is_a?(Hash)

      metadata_rules = sanitize_metadata_rules(parsed[:metadata_rules])
      parse_config   = build_parse_config(parsed)

      [parse_config, metadata_rules]
    end

    private

    def parse_json(raw)
      JSON.parse(raw)
    rescue JSON::ParserError => e
      raise Error, "Invalid config JSON: #{e.message}"
    end

    # Whitelist top-level parse keys (dropping metadata_rules and unknowns) and
    # sanitize the fields hash.
    def build_parse_config(parsed)
      config = {}
      PARSE_CONFIG_KEYS.each do |key|
        next unless parsed.key?(key)

        config[key] = key == :fields ? sanitize_fields(parsed[key]) : parsed[key]
      end
      config
    end

    # For each field: keep it, whitelist its option keys (drops `transform` marker
    # and any unrecognized key so add_field(**opts) never raises).
    def sanitize_fields(fields)
      return {} unless fields.is_a?(Hash)

      fields.each_with_object({}) do |(name, opts), acc|
        acc[name] = opts.is_a?(Hash) ? slice(opts, FIELD_KEYS) : opts
      end
    end

    # For each metadata rule:
    #   * hash rule  -> keep, whitelist keys (drops nested `transform` marker + unknowns)
    #   * non-hash   -> drop entirely (a bare "__ruby_transform__" String is a whole,
    #                   unreplayable Proc; passing it would suppress the gem's built-in
    #                   default and yield nil, or crash on .call).
    def sanitize_metadata_rules(rules)
      return {} unless rules.is_a?(Hash)

      rules.each_with_object({}) do |(name, rule), acc|
        next unless rule.is_a?(Hash)

        acc[name] = slice(rule, METADATA_RULE_KEYS)
      end
    end

    def slice(hash, allowed)
      hash.select { |key, _| allowed.include?(key) }
    end

    def deep_symbolize(obj)
      case obj
      when Hash
        obj.each_with_object({}) { |(key, value), acc| acc[key.to_sym] = deep_symbolize(value) }
      when Array
        obj.map { |value| deep_symbolize(value) }
      else
        obj
      end
    end
  end
end
