# frozen_string_literal: true

module EdiScanner
  # EDI 832 standard defaults
  # These are common values but vendors may override any of them
  module Defaults
    # Standard separators
    SEGMENT_SEPARATOR = '~'
    ELEMENT_SEPARATOR = '*'

    # Item boundary - new item starts when this segment is encountered
    ITEM_SEGMENT = 'LIN'

    # ISA header length (fixed per X12 standard)
    ISA_HEADER_LENGTH = 106

    # ISA separator positions
    ISA_ELEMENT_SEPARATOR_POSITION = 3
    ISA_SEGMENT_SEPARATOR_POSITION = 105

    # Common segment identifiers
    SEGMENTS = {
      item_identification: 'LIN',
      product_description: 'PID',
      item_physical_details: 'PO4',
      pricing: 'CTP',
      date_time: 'DTM',
      reference: 'REF',
      name: 'N1',
      quantity: 'QTY'
    }.freeze

    # Common product ID qualifiers (LIN segment)
    PRODUCT_ID_QUALIFIERS = {
      upc: 'UP',           # UPC-12
      ndc: 'ND',           # NDC (National Drug Code)
      vendor_catalog: 'VC', # Vendor's catalog number (SKU)
      vendor_item: 'VN',   # Vendor's item number
      gtin: 'EN'           # EAN/GTIN-13
    }.freeze

    # Common price type qualifiers (CTP segment)
    PRICE_QUALIFIERS = {
      invoice: 'INV',      # Invoice price
      msrp: 'MSR',         # Manufacturer's suggested retail
      net: 'NET',          # Net price
      awp: 'AWP',          # Average wholesale price
      wac: 'WAC'           # Wholesale acquisition cost
    }.freeze

    # Common date qualifiers (DTM segment)
    DATE_QUALIFIERS = {
      effective: '007',
      sale_start: '092',
      expiration: '093',
      available: '094'
    }.freeze

    # Default encoding - ASCII-8BIT allows reading any bytes
    # Conversion to UTF-8 happens in clean_segment with replacement
    ENCODING = 'ASCII-8BIT'

    # Get all defaults as a hash
    def self.to_h
      {
        segment_separator: SEGMENT_SEPARATOR,
        element_separator: ELEMENT_SEPARATOR,
        item_segment: ITEM_SEGMENT,
        encoding: ENCODING
      }
    end
  end
end
