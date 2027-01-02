# Changelog

All notable changes to this project will be documented in this file.

## [Unreleased]

### Added
- `EdiScanner::Invoice810` reads EDI 810 invoices: one document per invoice, with exact amounts and checks that
  the file is complete. `each_document` keeps only one invoice in memory at a time, and `each_item` only one item
- `Invoice810.new` takes field rules that replace the defaults, such as `header: { order_number: { segment: 'REF', index: 2 } }`
- A field rule can have a `transform`, a proc that makes the value from the text in the file, in every type
- Each item has the `errors` in its own lines
- A field rule of an item can be `required: true`, for an error on each item without the value
- `each_document` with `stream: true` gives one document at a time without holding its items, for a file with several large catalogs
- `EdiScanner::Acknowledgement855` reads EDI 855 order acknowledgements: each ordered line with the vendor's answers to it
- `EdiScanner::ShipNotice856` reads EDI 856 ship notices: each order with its own boxes and items
- `EdiScanner::Catalog832` reads EDI 832 catalogs like the other types: default rules, several catalogs in one file, and the
  lines of each company together. `EdiScanner.parse` and the other older calls keep working
- `EdiScanner.each_catalog` reads a file that holds several catalogs, such as one per customer, one catalog at a time
- `bigdecimal` as a runtime dependency
- Initial gem structure
- Streaming EDI 832 parser with coordinate-based extraction
- Sniffer for auto-detecting separators from ISA header
- Field definition DSL with index and qualifier-based extraction
- Transform support for field values
- Error collection with line context
