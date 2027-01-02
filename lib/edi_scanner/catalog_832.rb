# frozen_string_literal: true

module EdiScanner
  # EDI 832: a vendor's price catalog. A catalog can be very large, so read it with each_item.
  # A file can hold several catalogs, such as one per customer. Each item comes with the header of its own catalog.
  #
  # @example
  #   EdiScanner::Catalog832.new.each_item('catalog.edi') do |item, header|
  #     header[:customer_account]
  #     item[:price]                                  # the invoice price
  #     item[:prices].each { |price| price[:type] }   # every price, such as INV or AWP
  #   end
  #
  class Catalog832 < Base::Parser
    # Where each value is in a standard 832. To read one more field, add one line.
    DEFAULTS = {
      document_type: '832',
      first_segment: 'BCT',
      item_segment: 'LIN',
      summary_segments: %w[CTT],
      codes_start: { 'LIN' => 2 },

      header: {
        catalog_type: { segment: 'BCT', index: 1 },
        purpose: { segment: 'BCT', index: 10 }, # 00 is a full catalog, 04 only the changes
        # Some vendors use N1*ST or the ISA.
        customer_account: { segment: 'N1', index: 4, qualifier: { index: 1, value: 'BY' } }
      },

      # A company in the header, with the lines that belong to it
      party: {
        role: { segment: 'N1', index: 1 }, # such as BY (buyer) or VN (vendor)
        account_number: { segment: 'REF', index: 2, qualifier: { index: 1, value: '11' } }
      },

      item: {
        sku: { segment: 'LIN', after_qualifier: 'VC' }, # some vendors use VN; codes has both
        ndc: { segment: 'LIN', after_qualifier: %w[N4 ND] },
        upc: { segment: 'LIN', after_qualifier: %w[UI UP UN] },
        name: { segment: 'PID', index: 5, type: :text },
        price: { segment: 'CTP', index: 3, qualifier: { index: 2, value: 'INV' }, type: :decimal },
        quantity: { segment: 'N9', index: 2, qualifier: { index: 1, value: 'ZZ' }, type: :decimal }, # in stock
        expiration_date: { segment: 'DTM', index: 2, qualifier: { index: 1, value: %w[036 208] }, type: :date },
        manufacturer: { segment: 'N1', index: 2, qualifier: { index: 1, value: %w[SU MF] }, type: :text }
      },

      price: {
        type: { segment: 'CTP', index: 2 },
        amount: { segment: 'CTP', index: 3, type: :decimal }
      },

      pack: {
        size: { segment: 'PO4', index: 2 }, # as printed
        unit: { segment: 'PO4', index: 3 }
      },

      description: {
        type: { segment: 'PID', index: 1 },
        code: { segment: 'PID', index: 2 },
        text: { segment: 'PID', index: 5, type: :text }
      },

      reference: {
        type: { segment: 'REF', index: 1 },
        value: { segment: 'REF', index: 2 },
        description: { segment: 'REF', index: 3, type: :text },
        details: { segment: 'REF', index: 4 }
      },

      summary: {
        line_count: { segment: 'CTT', index: 1, type: :integer }
      },

      lists: {
        header: { parties: :party },
        item: { prices: :price, packs: :pack, descriptions: :description, references: :reference }
      },
      levels: { party: { starts: 'N1', holds: %w[N2 N3 N4 REF PER] } }
    }.freeze
    Ractor.make_shareable(DEFAULTS) # freezes the inner rules too
  end
end
