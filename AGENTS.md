# AGENTS.md

This file tells coding agents and people how to work in this repository. `CLAUDE.md` only points here.

## Project Overview

`edi_scanner` is a standalone Ruby gem that reads EDI files. An application passes a file path and gets plain Ruby data back. The gem says what the file says. It doesn't save data, know vendors or decide what a value means.

- **One class per EDI type**, such as `EdiScanner::Invoice810`. Every new type follows "One design for every type" below.
- **The 832 (Price/Sales Catalog) is older and has its own engine.** It gets fixes only. Never copy its style into a new type.
- **One runtime dependency:** `bigdecimal`, for exact amounts (Ruby 3.4 and later no longer include it by default).
- **Files are streamed**, so only one document or item is in memory at a time.
- **Problems are collected** with their line number. They don't crash.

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

## One design for every type

This covers every type except the 832.

```
lib/edi_scanner/
  invoice_810.rb     one file per type: where each field is
  base/parser.rb     shared: walks one document, reads its fields, converts values
  base/envelope.rb   shared: opens the file, splits it into documents, checks counts and control numbers
  base/overrides.rb  shared: puts an application's field rules in place of the defaults
  base/result.rb     shared: what comes back
```

```ruby
result = EdiScanner::Invoice810.new.parse(path)                    # every document at once
errors = EdiScanner::Invoice810.new.each_document(path) { |invoice| ... }   # one at a time, for a large file

# A file that differs from the defaults: send only the fields that differ
EdiScanner::Invoice810.new(
  header: { customer_account: { segment: 'N1', index: 4, qualifier: { index: 1, value: 'ST' } } }
)
```

An override replaces the whole default rule for that field, and the field keeps its type. It is read only in its own part of the document: a header field can't come from a segment after the first item. An application can't add a field, or change what starts an item or the summary. A new field is one line in `DEFAULTS`.

### Add an EDI type

1. Look at real files first. Write down where each field is.
2. Copy `invoice_810.rb` to `<name>_<type>.rb` and change `DEFAULTS`.
3. Add one `require_relative` in `lib/edi_scanner.rb`.
4. Add `test/<name>_<type>_test.rb` with made-up data.
5. Run `bundle exec rake`. `test/parser_contract_test.rb` checks the new type by itself.

### Rules

Checked by `test/parser_contract_test.rb`:

1. One file and one class per type, named after it: `Invoice810` in `invoice_810.rb`.
2. The class inherits from `Base::Parser` directly. A type never inherits from another type.
3. Everything about where a field is goes in the frozen `DEFAULTS` hash. No lambdas in it.
4. A field rule uses only `segment`, `index`, `after_qualifier`, `qualifier` and `type`. It has `index` or `after_qualifier`, never both. `after_qualifier` may be a list, and the first one found wins. `qualifier` may be a list, and all of them must match. The `value` in a qualifier may be a list, and any of them matches. `codes_start` lists every segment that a default `after_qualifier` reads. An item, and a part read from one of those segments, also returns all its `codes`.
5. A part that repeats, such as a charge, is a section of its own, read from one segment. `lists` says which sections hold it.
6. Of the shared methods, a type may replace only `build_document`, and only when its document has more levels than header, items and summary. The 856 does: its `HL` segments put items in boxes and orders.
7. A type adds no public methods. Applications use `parse` and `each_document`.

Checked in review:

8. Only `base/envelope.rb` opens the file or knows about separators.
9. A missing value is `nil`. An unreadable value is `nil` plus a `ParseError`. Amounts are `BigDecimal`, never `Float`.
10. While reading, only a wrong file type raises. Every other problem is reported, and an error message never contains text from the file. An override that can't work raises `ConfigurationError` in `new`, before any file is read.
11. Keep one document in memory at a time.
12. Change `base/` only when a type can't be described as data, and run every type's tests after it.
13. No registry, no `define_method` in `lib/`, no new dependency, no option that nothing uses yet.

### Tests and data

- This repository is public. Never commit a real EDI file, a pharmacy's details or a vendor's name.
- Every field in `DEFAULTS` has a test. So do a cut-off file, a wrong count and a value that can't be read.

## The 832

Everything from here on describes the 832 only.

`EdiScanner::Catalog832` (`catalog_832.rb`) gives the 832 the same kind of class as the other types. It only calls `EdiScanner.each` and `EdiScanner.extract_metadata`, with the separators and item segment from one config. It has no defaults, because the application describes the whole catalog, and it runs none of the other types' checks. Keep it that thin.

```ruby
catalog = EdiScanner::Catalog832.new(config: config, skip_duplicates: true)
catalog.extract_metadata(path, rules)
catalog.each_item(path) { |item| ... }   # one item at a time
```

One file can hold several catalogs, such as one per customer. `EdiScanner.each_catalog(path)` (`catalog_splitter.rb`) gives the path of each one, to read as above. It only splits the file. A file with one catalog is given back as it is.

### Architecture

#### Simplified Data Flow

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

#### Key Classes

| Class | File | Responsibility |
|-------|------|----------------|
| `Sniffer` | `lib/edi_scanner/sniffer.rb` | Reads first 106 bytes (ISA header) to detect separators |
| `Definition` | `lib/edi_scanner/definition.rb` | Configuration container; supports DSL and `from_hash` for hash-based config |
| `Field` | `lib/edi_scanner/field.rb` | Single field extraction rule (segment, index/qualifier, transform) |
| `Engine` | `lib/edi_scanner/engine.rb` | Core streaming parser - extracts immediately as segments arrive |
| `ParseError` | `lib/edi_scanner/parse_error.rb` | Structured error with field, type, message, line number |
| `Result` | `lib/edi_scanner/result.rb` | Container for items array and errors array |
| `Defaults` | `lib/edi_scanner/defaults.rb` | Standard EDI 832 constants (separators, segment IDs, qualifiers) |

#### Field Extraction Modes

1. **Index Mode**: `index: 3` extracts `elements[3]` from segment
2. **Qualifier Mode**: `after_qualifier: "VC"` finds "VC" in segment and returns next element

#### Key Design Decisions

- **No ItemBuffer**: Fields extracted immediately as segments arrive, not accumulated
- **Pre-indexed fields**: `Definition` groups fields by segment ID for O(1) lookup per line
- **First value wins**: For non-collect fields, first matching segment sets the value
- **Collect mode**: Fields with `collect: true` accumulate all matches into array
- **Optional duplicate handling**: `skip_duplicates: true` tracks seen SKUs (opt-in)

#### Configuration Precedence

**For separators** (highest priority first):
1. Explicit options (`:segment_separator`, `:element_separator`, `:item_segment`)
2. Hash config (from `config:`)
3. Sniffed/detected values from ISA header
4. Defaults from `EdiScanner::Defaults`

**For fields** (applied in order, all additive):
1. `config:` hash fields
2. DSL block `add_field` calls

### Usage Example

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

### Configuration Methods

The gem supports two configuration approaches that can be combined:

#### 1. DSL Block (shown above)
Best for scripts and single-use configurations.

#### 2. Hash-based Config (`config:` option)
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

#### Combining Configuration Methods

Hash config and DSL block can be combined (DSL adds to hash config):

```ruby
# Load base config from hash, add custom field via DSL
result = EdiScanner.parse('file.edi', config: base_config) do |config|
  config.add_field :custom_field, segment: 'REF', index: 2
end
```

#### Mapping Custom Schemas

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

### EDI 832 Reference

Standard segments:
- `ISA` - Interchange header (fixed 106 bytes, separators at positions 3 and 105)
- `LIN` - Item identification (qualifiers: UP=UPC, ND=NDC, VC=Vendor Catalog)
- `PID` - Product description (name typically at position 5)
- `PO4` - Item physical details (pack size at position 2, unit at position 3)
- `CTP` - Pricing (price type at position 2, value at position 3)
- `DTM` - Date/time reference (qualifier at position 1, date at position 2)

### Reference Implementation

The existing parser at `/home/jay/Documents/projects/scriptserve/scriptserve-backend/app/services/edi/inventory_832/parsers/secondary/base_parser.rb` demonstrates patterns this gem simplifies:
- Database-driven configuration → DSL block configuration
- Template method hooks → Transform procs
- Rails dependencies → Pure Ruby

## Test Fixtures

- `test/fixtures/standard_832.edi` - Valid file with 3 items, all fields present
- `test/fixtures/missing_fields.edi` - Items with missing segments for error testing
