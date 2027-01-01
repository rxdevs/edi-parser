# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

`edi_scanner` is a standalone Ruby gem for parsing EDI 832 (Price/Sales Catalog) files using a coordinate-based extraction approach. The gem is designed with:
- **One runtime dependency** - `bigdecimal`, for exact amounts (Ruby 3.4 and later no longer include it by default)
- **Streaming-first architecture** - O(1) memory via `File.foreach`
- **Immediate extraction** - fields extracted as segments arrive, no buffering
- **Coordinate-based extraction** - fields defined by `segment + index` or `segment + qualifier`
- **Graceful error handling** - collect errors with line context, don't crash

## Common Commands

```bash
# Run all tests and lint
bundle exec rake

# Run tests only
bundle exec rake test

# Run a single test file
bundle exec ruby -Ilib:test test/engine_test.rb

# Run a specific test
bundle exec ruby -Ilib:test test/engine_test.rb -n test_parses_standard_file

# Lint code
bundle exec rubocop

# Lint with auto-fix
bundle exec rubocop -A

# Build the gem
gem build edi_scanner.gemspec

# Interactive console with gem loaded
bundle exec rake console
```

## Architecture

### Simplified Data Flow

```
EdiScanner.parse(file) { |config| config.add_field ... }
       │
       ▼
   build_definition
       │
       ├──► Sniffer.detect (auto-detect separators from ISA header)
       │
       └──► Definition (holds fields indexed by segment)
               │
               ▼
            Engine.parse
               │
               └──► File.foreach (streams segments)
                       │
                       ├──► On LIN: emit previous item, start new
                       │
                       └──► On each segment: immediate field extraction (O(1) lookup)
                               │
                               ▼
                            Result (items + errors)
```

### Key Classes

| Class | File | Responsibility |
|-------|------|----------------|
| `Sniffer` | `lib/edi_scanner/sniffer.rb` | Reads first 106 bytes (ISA header) to detect separators |
| `Definition` | `lib/edi_scanner/definition.rb` | Configuration container; supports DSL and `from_hash` for hash-based config |
| `Field` | `lib/edi_scanner/field.rb` | Single field extraction rule (segment, index/qualifier, transform) |
| `Engine` | `lib/edi_scanner/engine.rb` | Core streaming parser - extracts immediately as segments arrive |
| `ParseError` | `lib/edi_scanner/parse_error.rb` | Structured error with field, type, message, line number |
| `Result` | `lib/edi_scanner/result.rb` | Container for items array and errors array |
| `Defaults` | `lib/edi_scanner/defaults.rb` | Standard EDI 832 constants (separators, segment IDs, qualifiers) |

### Field Extraction Modes

1. **Index Mode**: `index: 3` extracts `elements[3]` from segment
2. **Qualifier Mode**: `after_qualifier: "VC"` finds "VC" in segment and returns next element

### Key Design Decisions

- **No ItemBuffer**: Fields extracted immediately as segments arrive, not accumulated
- **Pre-indexed fields**: `Definition` groups fields by segment ID for O(1) lookup per line
- **First value wins**: For non-collect fields, first matching segment sets the value
- **Collect mode**: Fields with `collect: true` accumulate all matches into array
- **Optional duplicate handling**: `skip_duplicates: true` tracks seen SKUs (opt-in)

### Configuration Precedence

**For separators** (highest priority first):
1. Explicit options (`:segment_separator`, `:element_separator`, `:item_segment`)
2. Hash config (from `config:`)
3. Sniffed/detected values from ISA header
4. Defaults from `EdiScanner::Defaults`

**For fields** (applied in order, all additive):
1. `config:` hash fields
2. DSL block `add_field` calls

## Usage Example

```ruby
result = EdiScanner.parse('inventory.edi') do |config|
  config.add_field :sku, segment: 'LIN', after_qualifier: 'VC', required: true
  config.add_field :ndc, segment: 'LIN', after_qualifier: 'ND'
  config.add_field :name, segment: 'PID', index: 5
  config.add_field :price, segment: 'CTP', index: 3,
                   qualifier: { index: 2, value: 'INV' },
                   transform: ->(v) { v.to_f }
  config.add_field :all_prices, segment: 'CTP', index: 3, collect: true
end

result.items.each { |item| puts "#{item[:sku]}: $#{item[:price]}" }
```

## Configuration Methods

The gem supports two configuration approaches that can be combined:

### 1. DSL Block (shown above)
Best for scripts and single-use configurations.

### 2. Hash-based Config (`config:` option)
Best for web forms, JSON input, or dynamic configuration:

```ruby
result = EdiScanner.parse('file.edi', config: {
  segment_separator: '~',
  element_separator: '*',
  item_segment: 'LIN',
  fields: {
    sku: { segment: 'LIN', after_qualifier: 'VC', required: true },
    price: { segment: 'CTP', index: 3 }
  }
})

# Also supports array format:
config: {
  fields: [
    { name: :sku, segment: 'LIN', after_qualifier: 'VC' },
    { name: :price, segment: 'CTP', index: 3 }
  ]
}
```

### Combining Configuration Methods

Hash config and DSL block can be combined (DSL adds to hash config):

```ruby
# Load base config from hash, add custom field via DSL
result = EdiScanner.parse('file.edi', config: base_config) do |config|
  config.add_field :custom_field, segment: 'REF', index: 2
end
```

### Mapping Custom Schemas

For database-driven configurations (like `VendorEdiParserConfiguration`), create a mapper in your application:

```ruby
# In your Rails app
class EdiConfigMapper
  def self.from_vendor(vc)
    {
      segment_separator: vc.segment_separator,
      element_separator: vc.element_separator,
      item_segment: vc.item_identification_loop_id,
      fields: {
        sku: { segment: 'LIN', after_qualifier: vc.sku_splitter, required: true },
        ndc: { segment: 'LIN', after_qualifier: vc.ndc_splitter },
        # ... map other fields
      }.compact
    }
  end
end

# Usage
config = EdiConfigMapper.from_vendor(vendor.edi_config)
result = EdiScanner.parse(file_path, config: config)
```

## EDI 832 Reference

Standard segments:
- `ISA` - Interchange header (fixed 106 bytes, separators at positions 3 and 105)
- `LIN` - Item identification (qualifiers: UP=UPC, ND=NDC, VC=Vendor Catalog)
- `PID` - Product description (name typically at position 5)
- `PO4` - Item physical details (pack size at position 2, unit at position 3)
- `CTP` - Pricing (price type at position 2, value at position 3)
- `DTM` - Date/time reference (qualifier at position 1, date at position 2)

## Reference Implementation

The existing parser at `/home/jay/Documents/projects/scriptserve/scriptserve-backend/app/services/edi/inventory_832/parsers/secondary/base_parser.rb` demonstrates patterns this gem simplifies:
- Database-driven configuration → DSL block configuration
- Template method hooks → Transform procs
- Rails dependencies → Pure Ruby

## Test Fixtures

- `test/fixtures/standard_832.edi` - Valid file with 3 items, all fields present
- `test/fixtures/missing_fields.edi` - Items with missing segments for error testing
