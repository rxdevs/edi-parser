# frozen_string_literal: true

module EdiScanner
  # EDI 855: the vendor's answer to an order. Returns one document per order.
  #
  # @example
  #   result = EdiScanner::Acknowledgement855.new.parse('acknowledgement.edi')
  #   result.documents.each do |order|
  #     order.header[:order_number]
  #     order.items.each do |item|
  #       item[:quantity]                                       # ordered
  #       item[:answers].each { |answer| answer[:status] }      # such as IA (accepted) or IR (rejected)
  #     end
  #   end
  #
  class Acknowledgement855 < Base::Parser
    # Where each value is in a standard 855. To read one more field, add one line.
    DEFAULTS = {
      document_type: '855',
      first_segment: 'BAK',
      item_segment: 'PO1',
      summary_segments: %w[CTT], # the lines end here
      codes_start: { 'PO1' => 6, 'ACK' => 7 },

      header: {
        order_number: { segment: 'BAK', index: 3 },
        vendor_order_number: { segment: 'REF', index: 2, qualifier: { index: 1, value: 'VR' } }
      },

      # What was ordered
      item: {
        line_number: { segment: 'PO1', index: 1 }, # as the vendor prints it; position is the real place
        sku: { segment: 'PO1', after_qualifier: 'VN' }, # not VC, which can hold an NDC here
        ndc: { segment: 'PO1', after_qualifier: %w[ND N4] },
        quantity: { segment: 'PO1', index: 2, type: :decimal },
        unit: { segment: 'PO1', index: 3 },
        price: { segment: 'PO1', index: 4, type: :decimal }
      },

      # What the vendor says about it. For a substitute, the SKU and NDC differ from the ordered ones.
      answer: {
        status: { segment: 'ACK', index: 1 },
        quantity: { segment: 'ACK', index: 2, type: :decimal },
        sku: { segment: 'ACK', after_qualifier: 'VN' },
        ndc: { segment: 'ACK', after_qualifier: %w[ND N4] }
      },

      summary: {
        line_count: { segment: 'CTT', index: 1, type: :integer }
      },

      lists: { item: { answers: :answer } }
    }.freeze
    Ractor.make_shareable(DEFAULTS) # freezes the inner rules too
  end
end
