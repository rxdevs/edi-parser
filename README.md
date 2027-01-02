# EdiScanner

A Ruby gem that reads EDI files and gives back plain Ruby data.

| File | Class |
|------|-------|
| 810, a vendor's invoice | `EdiScanner::Invoice810` |
| 855, a vendor's answer to an order | `EdiScanner::Acknowledgement855` |
| 856, a ship notice | `EdiScanner::ShipNotice856` |
| 832, a price catalog | `EdiScanner::Catalog832` |

## Features

- **One runtime dependency** - `bigdecimal`, which Ruby 3.4 and later no longer include by default
- **Files are streamed** - `each_document` and `each_item` keep only one document or item in memory
- **Fields are described as data** - by `segment` and `index`, or by the code before the value
- **Problems are collected** - with their line number, so they don't stop the reading

## Installation

Add to your Gemfile:

```ruby
gem 'edi_scanner'
```

Or install directly:

```bash
gem install edi_scanner
```

## Reading an 810, 832, 855 or 856

Each type has its own class. Every class works the same way:

```ruby
result = EdiScanner::Invoice810.new.parse('invoice.edi')
invoice = result.documents.first

invoice.header[:invoice_number]   # => 'INV001'
invoice.header[:invoice_date]     # => Date.new(2027, 1, 15)
invoice.items.first[:sku]         # => 'SKU1'
invoice.items.first[:price]       # => BigDecimal('10.50')
invoice.items.first[:codes]       # => [['VN', 'SKU1'], ['N4', '00000000001']]
invoice.summary[:total]           # => BigDecimal('23.50')
invoice.summary[:charges].first[:amount]   # => BigDecimal('2.50')
```

A file can hold several documents. For a large file, `each_document` keeps only one in memory at a time:

```ruby
numbers = []
errors = EdiScanner::Invoice810.new.each_document('invoice.edi') { |document| numbers << document.header[:invoice_number] }

numbers   # => ['INV001']
errors    # => []
```

When one document is itself very large, `each_item` keeps only one item. It knows only at the end that a file was cut off:

```ruby
lines = []
errors = EdiScanner::Invoice810.new.each_item('invoice.edi') { |item, header| lines << [header[:invoice_number], item[:name]] }

lines.first   # => ['INV001', 'PRODUCT ONE']
errors        # => []
```

A document without items gives nothing here. The other ways to read do show it.

An 856 also gives the order and box of each item: `{ |item, header, order, box| ... }`. Their own `items` stay empty here.

An 832 can hold a large catalog for each of several customers. With `stream: true`, `each_document` gives one catalog at a time, and its items are read only when you ask for them:

```ruby
products = []
problems = []
EdiScanner::Catalog832.new.each_document('catalog.edi', stream: true) do |catalog|
  customer = catalog.header[:customer_account]
  catalog.items.each_slice(500) { |batch| batch.each { |item| products << [customer, item] } }
  problems.concat(catalog.errors)   # a catalog that was cut off has a missing_segment here
end
customer, product = products.first

customer                    # => 'SHOP1'
product[:sku]               # => 'SKU1'
product[:price]             # => BigDecimal('10.50')
product[:prices].first      # => { type: 'AWP', amount: BigDecimal('12') }
products.size               # => 2
problems                    # => []
```

- Each item comes once, and a product that the file repeats comes back each time.
- `errors` and `summary` are `nil` until the last item has been read, and `success?` is `false`. Only then is it known that a catalog was cut off.
- You can stop halfway. The next catalog is still read from its start. Items that you didn't read in the block can't be read later.
- This works for every type. An 856 gives each item with its order and box.

In an 855, each ordered line has the vendor's answers to it. A substitute is in the answer, so it never replaces what was ordered:

```ruby
order = EdiScanner::Acknowledgement855.new.parse('acknowledgement.edi').documents.first
line = order.items.last

order.header[:order_number]      # => 'PO001'
line[:sku]                       # => 'SKU2'
line[:answers].first[:status]    # => 'IS'
line[:answers].first[:sku]       # => 'SKU3'
```

An 856 has orders, and each order has its own boxes and items:

```ruby
notice = EdiScanner::ShipNotice856.new.parse('ship_notice.edi').documents.first
order = notice.orders.first

notice.header[:tracking_number]                 # => 'TRACK1'
order[:order_number]                            # => 'PO001'
order[:items].first[:quantity]                  # => 2
order[:boxes].first[:label]                     # => 'BOX1'
order[:boxes].first[:items] == order[:items]    # => true
```

`notice.items` has every item in the shipment. Some vendors have no box level and print the box labels on the item. Those are in `item[:boxes]`, and `order[:boxes]` is empty.

### What each class reads

| Type | Part | Fields |
|------|------|--------|
| 810 | `header` | `invoice_number`, `invoice_date`, `order_number`, `type_code`, `customer_account`, `ship_to_dea`, `due_date` |
| | each of `items` | `position`, `line_number`, `sku`, `ndc`, `upc`, `name`, `quantity`, `unit`, `price`, `codes`, `charges`, `taxes`, `errors` |
| | `summary` | `total`, `line_count`, `charges`, `taxes` |
| | each charge | `type` (`C` is a charge, `A` an allowance), `code`, `amount`, `description` |
| | each tax | `type`, `amount` |
| 832 | `header` | `catalog_type`, `purpose` (`00` is a full catalog, `04` only the changes), `customer_account`, `parties` |
| | each of `parties` | `role` (such as `BY`, the buyer), `account_number` |
| | each of `items` | `position`, `sku`, `ndc`, `upc`, `name`, `price`, `quantity` (in stock), `expiration_date`, `manufacturer`, `codes`, `prices`, `packs`, `descriptions`, `references`, `errors` |
| | each price | `type` (such as `INV`, the invoice price), `amount` |
| | each pack | `size`, `unit` |
| | each description | `type`, `code`, `text` |
| | each reference | `type`, `value`, `description`, `details` |
| | `summary` | `line_count` |
| 855 | `header` | `order_number`, `vendor_order_number` |
| | each of `items` | `position`, `line_number`, `sku`, `ndc`, `quantity`, `unit`, `price`, `codes`, `answers`, `errors` |
| | each answer | `status`, `quantity`, `sku`, `ndc`, `codes` |
| | `summary` | `line_count` |
| 856 | `header` | `shipment_number`, `notice_date`, `ship_date`, `carrier`, `tracking_number` |
| | each of `orders` | `order_number`, `boxes`, `items` |
| | each box | `label`, `tracking_number`, `items` (not for a box in `item[:boxes]`) |
| | each of `items` | `position`, `sku`, `ndc`, `upc`, `name`, `quantity`, `unit`, `codes`, `boxes`, `errors` |
| | `summary` | `level_count` |

- Quantities and amounts are `BigDecimal`, dates are `Date`, and identifiers are text, so leading zeros are kept.
- A value that isn't in the file is `nil`. One that can't be read is `nil` too, and has an error.
- `codes` has every code on the line with its value, also the ones that no field uses.

### When a file differs from the defaults

`DEFAULTS` says where each value is read. Send a rule for only the fields that differ:

```ruby
parser = EdiScanner::Invoice810.new(
  header: { customer_account: { segment: 'N1', index: 4, qualifier: { index: 1, value: 'ST' } } }
)

EdiScanner::Invoice810::DEFAULTS[:header][:order_number]                # => { segment: 'BIG', index: 4 }
invoice.header[:customer_account]                                       # => 'ACCT1'
parser.parse('invoice.edi').documents.first.header[:customer_account]   # => 'SHOP1'
```

| Option | Meaning |
|--------|---------|
| `segment` | The segment to read, such as `N1`. Only a header field can also be in the `ISA` or `GS` |
| `index` | The place of the value in it, from 1 |
| `after_qualifier` | Instead of `index`: the code that comes before the value, such as `VN`. In a list, the first one found wins |
| `qualifier` | Read the segment only if it has this value at this place. In a list, all must match |
| `transform` | A proc that gets the text from the file and returns the value you want |
| `required` | `true` for an error on each item without this value. Only for a field of an item |

Your rule replaces the whole default rule, and the field keeps its type unless you send a `transform`. A rule that can't work raises `EdiScanner::ConfigurationError` before any file is read.

A `transform` makes the value itself, so it can also read a date or an amount that a vendor writes in its own way:

```ruby
dashes = ->(text) { text.sub(/\A(\d{5})(\d{4})(\d{2})\z/, '\1-\2-\3') }
parser = EdiScanner::Invoice810.new(item: { ndc: { segment: 'IT1', after_qualifier: 'N4', transform: dashes } })

parser.parse('invoice.edi').documents.first.items.first[:ndc]   # => '00000-0000-01'
```

- It isn't called for a value that is missing or damaged.
- If it returns `nil`, a later line can still fill the field. So `NONE` can become `nil`.
- If it raises an `ArgumentError`, as `Date.strptime` and `BigDecimal` do for a text they can't read, the value is `nil` and has an error. Any other error is a mistake in the proc, so it is raised.

### Problems in a file

A problem doesn't stop the reading. `document.errors` has the problems in one document, and `result.errors` those of the file itself:

```ruby
result.success?                # => true
result.errors                  # => []
invoice.errors                 # => []
invoice.items.first[:errors]   # => []
```

`item[:errors]` has the problems in the lines of that item. They are in `document.errors` too.

Each error has an `error_type`, `message`, `segment_type` and `line_number`, and a wrong count also has `expected` and `actual`. A message never contains text from the file.

| `error_type` | Meaning |
|--------------|---------|
| `missing_segment` | A start or an end is missing. The file is often cut off |
| `unread_segment` | A line that was not read, because its start is damaged or it is outside a document. In an item, the rest of the item isn't read either: those lines can belong to the next one |
| `segment_count_mismatch`, `document_count_mismatch`, `group_count_mismatch` | The file says it has more or fewer parts than were read |
| `line_count_mismatch`, `level_count_mismatch` | The same, for the lines of an 810, 832 or 855 and the levels of an 856 |
| `control_number_mismatch` | A start and an end don't belong together |
| `invalid_format` | A value can't be read |
| `missing_value` | An item doesn't have a value that your rule requires. The file itself can be complete |
| `missing_order` | In an 856, a box or an item whose order isn't there. The item is still in `notice.items` |
| `wrong_document_type` | Another type of document is in between |

After `missing_segment`, `unread_segment` or a count that doesn't match, items can be missing. Look for these before you treat a catalog as complete. The others are about a value or a number.

Only a file with nothing but other types raises an error:

```ruby
begin
  EdiScanner::Invoice810.new.parse('ship_notice.edi')
rescue EdiScanner::WrongDocumentTypeError => e
  e.message   # => 'expected 810, file has 856'
end
```

## The older 832 calls

Use `EdiScanner::Catalog832` in new code. These older calls read only an 832. They have no defaults, so you describe the whole catalog, in one of the ways below.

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

The first value found for a field wins. With `collect: true`, the field is a list of every value found.

Separators come from your options first, then from `config:`, then from the file's header.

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
# Override external_customer_id to use the ISA header, for vendors that put it there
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

### Files with Several Catalogs

One 832 file can hold a catalog for each of several customers. `each_catalog` gives the path of each one, to read as usual:

```ruby
EdiScanner.each_catalog('file.edi') do |path|
  customer = EdiScanner.extract_metadata(path)[:external_customer_id]
  EdiScanner.each(path, config: config).each { |item| save(customer, item) }
end
```

A file with one catalog is given back as it is. Otherwise each path is a temporary file, deleted when the block ends.

### Optional Behaviors (Opt-in)

These options are **off by default** to keep the gem vendor-agnostic. Use them only if your application needs the extra behavior.

```ruby
# Field-level validation (raw value, before transform)
config.add_field :price, segment: 'CTP', index: 3,
                 qualifier: { index: 2, value: 'INV' },
                 validate: ->(raw) { raw.match?(/\A\d+(\.\d+)?\z/) || "Invalid price: #{raw}" }

# Emit error for blank values even if field is optional
config.add_field :ndc, segment: 'LIN', after_qualifier: 'ND', error_on_blank: true

# Stop parsing an item when a critical field is missing
result = EdiScanner.parse('file.edi', fail_fast_fields: [:sku]) do |config|
  config.add_field :sku, segment: 'LIN', after_qualifier: 'VC', required: true
end

# Fail-fast on required fields, scoped to item boundary only
result = EdiScanner.parse('file.edi',
                          fail_fast_required: true,
                          fail_fast_required_scope: :item_segment) do |config|
  config.add_field :sku, segment: 'LIN', after_qualifier: 'VC', required: true
  config.add_field :name, segment: 'PID', index: 5, required: true
end

# Add parsing status metadata to items (application-friendly output)
result = EdiScanner.parse('file.edi', enhance_items: true) do |config|
  config.add_field :sku, segment: 'LIN', after_qualifier: 'VC', required: true
end

# Scan metadata past the first LIN (for vendor-specific header fields after item start)
metadata = EdiScanner.extract_metadata('file.edi', {
  catalog_type: { segment: 'PID', index: 2 }
}, scan_through_item: true, max_items: 1)

# Leave out an item whose SKU was already read
result = EdiScanner.parse('file.edi', config: config, skip_duplicates: true)
```

By default, items contain extracted fields plus `:_errors` when present; consumers can shape results as needed.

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
