# EdiScanner

A Ruby gem for parsing EDI 832 (Price/Sales Catalog) files using coordinate-based extraction.

## Features

- **Zero runtime dependencies** - pure Ruby only
- **Streaming-first architecture** - O(1) memory via `File.foreach`
- **Immediate extraction** - fields extracted as segments arrive, no buffering
- **Coordinate-based extraction** - fields defined by `segment + index` or `segment + qualifier`
- **Graceful error handling** - collect errors with line context, don't crash

## Installation

Add to your Gemfile:

```ruby
gem 'edi_scanner'
```

Or install directly:

```bash
gem install edi_scanner
```

## Usage

### DSL Configuration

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
result.errors.each { |e| puts "Error: #{e.message} on line #{e.line}" }
```

### Hash-based Configuration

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
```

### Field Extraction Modes

1. **Index Mode**: `index: 3` extracts `elements[3]` from segment
2. **Qualifier Mode**: `after_qualifier: "VC"` finds "VC" in segment and returns next element

### Date Parsing

Automatically parse date strings to Ruby `Date` objects:

```ruby
config.add_field :exp_date, segment: 'DTM', index: 2, date_format: :CCYYMMDD
# Input: "20251231" → Output: Date object (2025-12-31)
```

#### Supported Date Formats

| Format | Pattern | Example |
|--------|---------|---------|
| `:CCYYMMDD` / `:YYYYMMDD` | `%Y%m%d` | `20231013` |
| `:YYMMDD` | `%y%m%d` | `231013` |
| `:MMDDYYYY` | `%m%d%Y` | `10132023` |
| `:MMDDYY` | `%m%d%y` | `101323` |
| `:DDMMYYYY` | `%d%m%Y` | `13102023` |
| `:DDMMYY` | `%d%m%y` | `131023` |

Custom strptime formats are also supported:

```ruby
config.add_field :date, segment: 'DTM', index: 2, date_format: '%Y-%m-%d'
```

Date parsing happens before transforms, so you can chain them:

```ruby
config.add_field :exp_date, segment: 'DTM', index: 2,
                 date_format: :CCYYMMDD,
                 transform: ->(d) { d.strftime('%m/%d/%Y') }
# Input: "20231013" → Output: "10/13/2023"
```

Invalid dates return the original string (no error raised).

### Metadata Extraction

Extract file-level metadata (header information) before parsing items:

```ruby
# Basic usage - extracts all built-in metadata
metadata = EdiScanner.extract_metadata('file.edi')
# => { is_832: true, catalog_type: "PC", external_customer_id: "987654321" }
```

#### Built-in Metadata Fields

| Field | Description | Source |
|-------|-------------|--------|
| `is_832` | Boolean - true if ST*832 found | ST segment |
| `catalog_type` | Catalog type code (e.g., "PC") | BCT segment |
| `external_customer_id` | Buyer ID (can be overridden) | N1*BY segment, index 4 |

#### Custom Extraction Rules

Override `external_customer_id` or add custom fields:

```ruby
# Override external_customer_id to use ISA header (Integral-style vendors)
metadata = EdiScanner.extract_metadata('file.edi', {
  external_customer_id: { segment: 'ISA', index: 8 }
})
# => { is_832: true, catalog_type: "PC", external_customer_id: "16172" }

# Add custom fields
metadata = EdiScanner.extract_metadata('file.edi', {
  vendor_id: { segment: 'N1', index: 4, qualifier: { index: 1, value: 'VN' } }
})

# Using after_qualifier
metadata = EdiScanner.extract_metadata('file.edi', {
  vendor_qualifier: { segment: 'N1', after_qualifier: '91' }
})

# Fully custom extraction via proc
metadata = EdiScanner.extract_metadata('file.edi', {
  custom_field: ->(segment_id, elements, raw_line) {
    return elements[2] if segment_id == 'REF' && elements[1] == 'ZZ'
    nil
  }
})
```

Metadata extraction stops at the first item segment (LIN) for efficiency.

## EDI 832 Segments Reference

| Segment | Description | Common Fields |
|---------|-------------|---------------|
| `LIN` | Item identification | SKU (VC), NDC (ND), UPC (UP) |
| `PID` | Product description | Name at index 5 |
| `PO4` | Item physical details | Pack size (2), Unit (3) |
| `CTP` | Pricing | Price type (2), Value (3) |
| `DTM` | Date/time | Qualifier (1), Date (2) |

## Development

```bash
# Run all tests and lint
bundle exec rake

# Run tests only
bundle exec rake test

# Run a specific test
bundle exec ruby -Ilib:test test/engine_test.rb -n test_parses_standard_file

# Lint with auto-fix
bundle exec rubocop -A
```

## Web Debug Tool

A web-based debug interface is included at `web/`. See [web/README.md](web/README.md) for details.

```bash
cd web
bundle install
bundle exec puma -p 9292
```

## License

MIT
