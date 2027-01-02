# frozen_string_literal: true

module EdiScanner
  # EDI 856: a ship notice. Returns one document per shipment, with the orders in it.
  #
  # @example
  #   result = EdiScanner::ShipNotice856.new.parse('ship_notice.edi')
  #   result.documents.each do |notice|
  #     notice.header[:shipment_number]
  #     notice.items                       # every item in the shipment
  #     notice.orders.each do |order|
  #       order[:order_number]
  #       order[:items]                    # every item in this order, in a box or not
  #       order[:boxes].each { |box| box[:items] }
  #     end
  #   end
  #
  class ShipNotice856 < Base::Parser
    # An item whose order is missing is only in items, and errors says so.
    Document = Data.define(:position, :control_number, :header, :orders, :items, :summary, :errors) do
      def success?
        errors.empty?
      end
    end

    # Where each value is in a standard 856. To read one more field, add one line.
    DEFAULTS = {
      document_type: '856',
      first_segment: 'BSN',
      item_segment: 'LIN', # holds an item's codes; the item itself starts at its HL
      summary_segments: %w[CTT],
      codes_start: { 'LIN' => 2 },

      header: {
        shipment_number: { segment: 'BSN', index: 2 },
        notice_date: { segment: 'BSN', index: 3, type: :date },
        ship_date: { segment: 'DTM', index: 2, qualifier: { index: 1, value: '011' }, type: :date },
        carrier: { segment: 'TD5', index: 3 },
        tracking_number: { segment: 'REF', index: 2, qualifier: { index: 1, value: '2I' } }
      },

      order: {
        order_number: { segment: 'PRF', index: 1 }
      },

      box: {
        label: { segment: 'MAN', index: 2, qualifier: { index: 1, value: 'GM' } },
        tracking_number: { segment: 'MAN', index: 5, qualifier: { index: 4, value: 'CP' } }
      },

      item: {
        sku: { segment: 'LIN', after_qualifier: %w[VN VC] }, # the first one found wins, in this order
        ndc: { segment: 'LIN', after_qualifier: %w[ND N4] },
        upc: { segment: 'LIN', after_qualifier: %w[UI UP UN] },
        name: { segment: 'PID', index: 5, type: :text },
        quantity: { segment: 'SN1', index: 2, type: :decimal }, # shipped
        unit: { segment: 'SN1', index: 3 }
      },

      summary: {
        level_count: { segment: 'CTT', index: 1, type: :integer } # counts every HL, not only the items
      },

      # Some vendors have no box level and print the box labels on the item.
      lists: { item: { boxes: :box } }
    }.freeze
    Ractor.make_shareable(DEFAULTS) # freezes the inner rules too

    # What each HL holds. Another kind, such as a pallet, is not read, but the levels inside it are.
    LEVELS = { 'S' => :header, 'O' => :order, 'P' => :box, 'I' => :item }.freeze
    LEVEL_CODE = /\A[A-Z0-9]{1,2}\z/
    private_constant :LEVELS, :LEVEL_CODE

    private

    def build_document(transaction, &)
      parts = { header: blank_section(:header), summary: blank_section(:summary), orders: [], items: [] }
      errors = []
      levels = {}
      counts = Hash.new(0)
      section = :header

      transaction.segments.each do |segment|
        section = readable_section(segment, section, errors)
        if segment.id == 'HL'
          finish_item(parts, errors, &)
          section = start_level(segment, parts, levels, counts, errors)
        end
        if @defaults[:summary_segments].include?(segment.id)
          finish_item(parts, errors, &)
          section = :summary
        end
        next unless section

        if section == :item && segment.id == @defaults[:item_segment]
          parts[:item][:codes].concat(read_codes(segment, errors))
        end
        read_fields(section, segment, parts[section], errors)
        add_to_lists(section, segment, parts, errors)
      end

      finish_item(parts, errors, &)
      check_count(:level_count, transaction, parts[:summary], counts[:levels], errors)
      Document.new(position: transaction.position, control_number: transaction.control_number,
                   errors: transaction.errors + errors, **parts.slice(:header, :orders, :items, :summary))
    end

    # Puts a new order, box or item in its place, and returns its section.
    # Box labels can't link them, because a label can repeat.
    def start_level(segment, parts, levels, counts, errors)
      counts[:levels] += 1
      number, parent, code = (1..3).map { |index| segment[index] }
      errors << unreadable_error(:level, segment) unless code&.match?(LEVEL_CODE)
      section = LEVELS[code]
      order, box = levels[parent]
      errors << missing_order_error(section, segment) if %i[box item].include?(section) && !order

      case section
      when :order
        parts[:orders] << (order = parts[:order] = { **blank_section(:order), boxes: [], items: [] })
      when :box
        box = parts[:box] = { **blank_section(:box), items: [] }
        order[:boxes] << box if order
      when :item
        parts[:item] = { position: counts[:items] += 1, **blank_section(:item), codes: [] }
        parts[:place] = [order, box]
        parts[:item_line] = segment.line_number
      end

      levels[number] = levels.key?(number) ? [] : [order, box] if number # used twice, it links to nothing
      section
    end

    def missing_order_error(section, segment)
      ParseError.new(error_type: :missing_order, segment_type: 'HL', line_number: segment.line_number,
                     message: "Can't find the order of this #{section}")
    end
  end
end
