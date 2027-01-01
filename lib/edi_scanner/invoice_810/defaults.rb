# frozen_string_literal: true

module EdiScanner
  module Invoice810
    # Where each value is in a standard 810. To read one more field, add one line.
    DEFAULTS = {
      document_type: '810',
      item_segment: 'IT1',
      summary_segments: %w[TDS CTT], # the lines end here
      summary_segments_without_total: %w[CAD AMT CTT], # with a TDS, a CAD before it is part of a line
      codes_start: { 'IT1' => 6 },

      header: {
        invoice_number: { segment: 'BIG', index: 2 },
        invoice_date: { segment: 'BIG', index: 1, type: :date },
        order_number: { segment: 'BIG', index: 4 },
        type_code: { segment: 'BIG', index: 7 },
        customer_account: { segment: 'REF', index: 2, qualifier: { index: 1, value: 'IT' } },
        ship_to_dea: { segment: 'N1', index: 4, qualifier: [{ index: 1, value: 'ST' }, { index: 3, value: '11' }] },
        due_date: { segment: 'ITD', index: 6, type: :date }
      },

      item: {
        line_number: { segment: 'IT1', index: 1 }, # as the vendor prints it; position is the real place
        sku: { segment: 'IT1', after_qualifier: %w[VN VC] }, # the first one found wins, in this order
        ndc: { segment: 'IT1', after_qualifier: %w[ND N4] },
        upc: { segment: 'IT1', after_qualifier: %w[UI UP UN] },
        name: { segment: 'PID', index: 5, type: :text },
        quantity: { segment: 'IT1', index: 2, type: :decimal },
        unit: { segment: 'IT1', index: 3 },
        price: { segment: 'IT1', index: 4, type: :decimal }
      },

      summary: {
        total: { segment: 'TDS', index: 1, type: :cents },
        line_count: { segment: 'CTT', index: 1, type: :integer }
      },

      # type is C for a charge and A for an allowance. The amount is as printed, so an allowance is not negative.
      charge: {
        type: { segment: 'SAC', index: 1 },
        code: { segment: 'SAC', index: 2 },
        amount: { segment: 'SAC', index: 5, type: :cents },
        description: { segment: 'SAC', index: 15, type: :text }
      },

      tax: {
        type: { segment: 'TXI', index: 1 },
        amount: { segment: 'TXI', index: 2, type: :decimal } # dollars, unlike TDS and SAC
      }
    }.freeze
  end
end
