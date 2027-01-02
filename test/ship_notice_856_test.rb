# frozen_string_literal: true

require 'test_helper'

# The checks every type shares, such as control numbers, are in invoice_810_test.rb.
class ShipNotice856Test < Minitest::Test
  include TestHelper

  BSN = 'BSN*00*SHIP1*20270102*1200'
  SHIPMENT = 'HL*1**S'
  LINE = 'LIN**VN*SKU1'

  def test_reads_a_ship_notice
    notice = only_notice(
      BSN, SHIPMENT, 'TD5*O*2*CARR', 'REF*BM*OTHER', 'REF*2I*TRACK1', 'DTM*067*20270105', 'DTM*011*20270103',
      'HL*2*1*O', 'PRF*PO001', 'HL*3*2*P', 'MAN*GM*LABEL1**CP*TRACK2',
      'HL*4*3*I', 'LIN*1*UP*300000000001*ND*00000000001*VC*SKU1', 'SN1**5*EA', 'PID*F****PRODUCT ONE', 'CTT*4'
    )
    item = { position: 1, sku: 'SKU1', ndc: '00000000001', upc: '300000000001', name: 'PRODUCT ONE', quantity: 5, unit: 'EA',
             codes: [%w[UP 300000000001], %w[ND 00000000001], %w[VC SKU1]], boxes: [], errors: [] }

    assert_equal({ shipment_number: 'SHIP1', notice_date: Date.new(2027, 1, 2), ship_date: Date.new(2027, 1, 3),
                   carrier: 'CARR', tracking_number: 'TRACK1' }, notice.header)
    assert_equal [{ order_number: 'PO001', boxes: [{ label: 'LABEL1', tracking_number: 'TRACK2', items: [item] }],
                    items: [item] }], notice.orders
    assert_equal [item], notice.items
    assert_equal({ level_count: 4 }, notice.summary)
    assert_equal [1, '0'], [notice.position, notice.control_number]
    assert_predicate notice, :success?
  end

  # The same label is in two orders, so the label can't say which order an item is in.
  def test_three_orders_keep_their_own_boxes_and_items
    notice = only_notice(
      BSN, SHIPMENT,
      'HL*2*1*O', 'PRF*PO1', 'HL*3*2*P', 'MAN*GM*SAME', 'HL*4*3*I', 'LIN**VN*A', 'HL*5*3*I', 'LIN**VN*B',
      'HL*6*2*P', 'MAN*GM*OTHER', 'HL*7*6*I', 'LIN**VN*C',
      'HL*8*1*O', 'PRF*PO2', 'HL*9*8*P', 'MAN*GM*SAME', 'HL*10*9*I', 'LIN**VN*D',
      'HL*11*1*O', 'PRF*PO3', 'HL*12*11*I', 'LIN**VN*E', 'CTT*12'
    )

    assert_equal [['PO1', [['SAME', %w[A B]], ['OTHER', %w[C]]], %w[A B C]], ['PO2', [['SAME', %w[D]]], %w[D]],
                  ['PO3', [], %w[E]]], outline(notice)
    assert_equal((1..5).to_a, notice.items.map { |item| item[:position] })
    assert_predicate notice, :success?
  end

  def test_each_item_comes_with_its_order_and_box
    body = [BSN, SHIPMENT, 'HL*2*1*O', 'HL*3*2*P', 'MAN*GM*BOX1', 'HL*4*3*I', LINE, 'SN1**5*EA', 'HL*5*2*P', 'MAN*GM*BOX2', 'HL*6*5*I',
            LINE, 'MAN*GM*LABEL', 'CTT*6']
    with_documents('856', [body]) do |path|
      read = []
      errors = EdiScanner::ShipNotice856.new.each_item(path) do |item, header, order, box|
        read << [item, header[:shipment_number], order[:boxes].size, box[:label]]
      end

      first, second = EdiScanner::ShipNotice856.new.parse(path).documents[0].items
      assert_equal [[first, 'SHIP1', 1, 'BOX1'], [second, 'SHIP1', 2, 'BOX2']], read
      assert_empty errors
    end
  end

  def test_levels_are_linked_by_number_and_not_by_their_place_in_the_file
    notice = only_notice(
      BSN, SHIPMENT, 'HL*2*1*O', 'PRF*PO1', 'HL*3*1*O', 'PRF*PO2', 'HL*4*2*P', 'MAN*GM*BOX1', 'HL*5*3*I', 'LIN**VN*B',
      'HL*6*4*I', 'LIN**VN*A'
    )

    assert_equal [['PO1', [['BOX1', %w[A]]], %w[A]], ['PO2', [], %w[B]]], outline(notice)
  end

  def test_box_labels_on_the_item
    items = only_notice(BSN, SHIPMENT, 'HL*2*1*O', 'PRF*PO1', 'HL*3*2*I', LINE, 'MAN*GM*LABEL1', 'MAN*GM*LABEL2',
                        'HL*4*2*I', LINE, 'MAN*GM*LABEL3**ZZ*OTHER').orders[0][:items]

    assert_equal([%w[LABEL1 LABEL2], %w[LABEL3]], items.map { |item| item[:boxes].map { |box| box[:label] } })
    assert_nil items[1][:boxes][0][:tracking_number]
  end

  def test_every_code_for_an_identifier
    { 'VN' => :sku, 'VC' => :sku, 'ND' => :ndc, 'N4' => :ndc, 'UI' => :upc, 'UP' => :upc, 'UN' => :upc }.each do |code, field|
      item = only_notice(BSN, SHIPMENT, 'HL*2*1*O', 'HL*3*2*I', "LIN**#{code}*A", 'LIN**LT*LOT1').items[0]

      assert_equal({ field => 'A' }, item.slice(:sku, :ndc, :upc).compact, code)
      assert_equal [[code, 'A'], %w[LT LOT1]], item[:codes]
    end
  end

  def test_level_of_another_kind_is_passed_through
    notice = only_notice(BSN, SHIPMENT, 'HL*2*1*O', 'PRF*PO1', 'HL*3*2*T', 'MAN*GM*PALLET', 'REF*2I*PALLET', 'HL*4*3*P',
                         'MAN*GM*BOX1', 'HL*5*4*I', LINE)

    assert_equal [['PO1', [['BOX1', %w[SKU1]]], %w[SKU1]]], outline(notice)
    assert_nil notice.header[:tracking_number]
    assert_predicate notice, :success?
  end

  def test_shipment_with_an_unknown_parent_is_not_a_problem
    assert_predicate only_notice(BSN, 'HL*1*0*S', 'HL*2*1*O', 'HL*3*2*I', LINE), :success?
  end

  def test_item_or_box_without_its_order_is_kept_and_reported
    notice = only_notice(BSN, SHIPMENT, 'HL*2*1*O', 'PRF*PO1', 'HL*3*9*P', 'HL*4*3*I', 'LIN**VN*A', 'HL*5**I', 'LIN**VN*B')

    assert_equal [['PO1', [], []]], outline(notice)
    assert_equal(%w[A B], notice.items.map { |item| item[:sku] })
    assert_equal({ type: :missing_order, message: "Can't find the order of this box", line: 8, segment_type: 'HL' },
                 notice.errors[0].to_h)
    assert_equal(%i[missing_order] * 3, notice.errors.map(&:error_type))
  end

  def test_item_without_a_parent_is_not_put_in_an_order_without_a_number
    notice = only_notice(BSN, SHIPMENT, 'HL**1*O', 'PRF*PO1', 'HL*3**I', LINE)

    assert_equal [['PO1', [], []]], outline(notice)
    assert_equal [[:missing_order, nil, 'HL']], summarize(notice.errors)
  end

  # Nobody knows which of the two orders the item and the box are in, so they are in neither.
  def test_a_level_number_that_is_used_twice_is_not_a_link
    body = [BSN, SHIPMENT, 'HL*2*1*O', 'PRF*PO1', 'HL*2*1*O', 'PRF*PO2', 'HL*3*1*O', 'PRF*PO3', 'HL*4*2*I', 'LIN**VN*A',
            'HL*5*2*P', 'MAN*GM*BOX1', 'HL*6*5*I', 'LIN**VN*B', 'HL*7*3*I', 'LIN**VN*C', 'HL*7*3*I', 'LIN**VN*D']
    notice = only_notice(*body)

    assert_equal [['PO1', [], []], ['PO2', [], []], ['PO3', [], %w[C D]]], outline(notice)
    assert_equal(%w[A B C D], notice.items.map { |item| item[:sku] })
    assert_equal [[:missing_order, nil, 'HL']] * 3, summarize(notice.errors)
    with_documents('856', [body]) do |path|
      placed = EdiScanner::ShipNotice856.new.to_enum(:each_item, path).map { |item, _header, order, _box| [item[:sku], order && order[:order_number]] }

      assert_equal [['A', nil], ['B', nil], %w[C PO3], %w[D PO3]], placed
    end
  end

  def test_level_that_can_not_be_read_is_reported
    ["HL*3*2*\xFF", 'HL*3*2'].each do |level|
      errors = only_notice(BSN, SHIPMENT, 'HL*2*1*O', level, LINE).errors

      assert_equal [[:invalid_format, :level, 'HL']], summarize(errors), level.inspect
    end
  end

  def test_item_values_do_not_change_the_order_or_the_header
    notice = only_notice(BSN, SHIPMENT, 'HL*2*1*O', 'PRF*PO1', 'HL*3*2*I', LINE, 'REF*2I*X', 'DTM*011*20270109', 'PRF*X')

    assert_equal [nil, nil, 'PO1'], [*notice.header.values_at(:tracking_number, :ship_date), notice.orders[0][:order_number]]
  end

  def test_the_header_gets_no_values_of_an_order_whose_level_is_damaged
    notice = only_notice(BSN, SHIPMENT, "H\xFFL*2*1*O", 'PRF*PO1', 'REF*2I*X', 'DTM*011*20270109', 'HL*3*2*I', LINE)

    assert_equal [nil, nil], notice.header.values_at(:tracking_number, :ship_date)
    assert_equal(%i[unread_segment missing_order], notice.errors.map(&:error_type))
  end

  def test_streamed_items_come_with_their_order_and_box
    with_documents('856', [[BSN, SHIPMENT, 'HL*2*1*O', 'PRF*PO1', 'HL*3*2*P', 'MAN*GM*BOX1', 'HL*4*3*I', 'LIN**VN*A', 'HL*5*2*I', 'LIN**VN*B']]) do |path|
      EdiScanner::ShipNotice856.new.each_document(path, stream: true) do |notice|
        assert_equal([%w[A PO1 BOX1], ['B', 'PO1', nil]], notice.items.map { |item, order, box| [item[:sku], order[:order_number], box && box[:label]] })
      end
    end
  end

  # The HL line of an item is its own too, so an item whose order is missing says so.
  def test_each_item_has_the_problems_in_its_own_lines
    notice = only_notice(BSN, SHIPMENT, 'HL*2*1*O', 'HL*3*2*I', 'LIN**VN*A', 'SN1**X*EA', 'HL*4*9*P', 'HL*5*4*I', 'LIN**VN*B', 'CTT*Z')

    assert_equal [%i[quantity], [nil]], [notice.items[0][:errors].map(&:field_name), notice.items[1][:errors].map(&:field_name)]
    assert_equal :missing_order, notice.items[1][:errors][0].error_type
    assert_equal([:quantity, nil, nil, :level_count], notice.errors.map(&:field_name))
  end

  def test_missing_values_are_nil_without_an_error
    notice = only_notice('BSN', SHIPMENT, 'HL*2*1*O', 'HL*3*2*P', 'HL*4*3*I')

    assert_equal [nil], notice.header.values.uniq
    assert_equal [nil, nil, nil], [notice.orders[0][:order_number], *notice.orders[0][:boxes][0].values_at(:label, :tracking_number)]
    assert_equal [nil], notice.items[0].except(:position, :codes, :boxes, :errors).values.uniq
    assert_predicate notice, :success?
  end

  def test_unreadable_values_are_nil_with_an_error
    notice = only_notice('BSN*00*SHIP1*20271301', SHIPMENT, 'HL*2*1*O', 'HL*3*2*I', "LIN**VN*12\xFF34", 'SN1**X*EA')

    assert_equal [nil, nil, nil], [notice.header[:notice_date], *notice.items[0].values_at(:sku, :quantity)]
    assert_equal [[:invalid_format, :notice_date, 'BSN'], [:invalid_format, :codes, 'LIN'], [:invalid_format, :sku, 'LIN'],
                  [:invalid_format, :quantity, 'SN1']], summarize(notice.errors)
  end

  def test_wrong_level_count
    error = only_notice(BSN, SHIPMENT, 'HL*2*1*O', 'HL*3*2*I', LINE, 'CTT*1').errors.first

    assert_equal({ type: :level_count_mismatch, message: 'CTT says 1, read 3', line: 9, segment_type: 'CTT', expected: 1,
                   actual: 3 }, error.to_h)
  end

  def test_its_own_error_types_are_listed
    errors = only_notice(BSN, SHIPMENT, 'HL*2*1*I', 'CTT*1').errors

    assert_equal(%i[missing_order level_count_mismatch], errors.map(&:error_type))
    assert_empty errors.map(&:error_type) - EdiScanner::ParseError::TYPES
  end

  def test_file_that_is_cut_off
    result = parse([BSN, SHIPMENT, 'HL*2*1*O', 'HL*3*2*I', LINE, 'HL*4*2*I', LINE], cut: 4)

    assert_equal(['SKU1', nil], result.documents[0].items.map { |item| item[:sku] })
    assert_equal [[:missing_segment, nil, 'SE']], summarize(result.documents[0].errors)
    refute_predicate result, :success?
  end

  def test_two_shipments_in_one_file
    body = [SHIPMENT, 'HL*2*1*O', 'PRF*PO1', 'HL*3*2*I', LINE]
    result = parse([BSN, *body], ['BSN*00*SHIP2*20270102', *body])

    assert_equal([['SHIP1', 1], ['SHIP2', 1]], result.documents.map { |notice| [notice.header[:shipment_number], notice.items.size] })
    assert_predicate result, :success?
  end

  def test_one_field_can_be_replaced
    parser = EdiScanner::ShipNotice856.new(header: { tracking_number: { segment: 'REF', index: 2, qualifier: { index: 1, value: 'CN' } } })
    notice = parse_documents(parser, [BSN, SHIPMENT, 'REF*2I*A', 'REF*CN*B']).documents[0]

    assert_equal %w[SHIP1 B], notice.header.values_at(:shipment_number, :tracking_number)
  end

  private

  def parse(*bodies, **)
    parse_documents(EdiScanner::ShipNotice856.new, *bodies, **)
  end

  def only_notice(*body)
    result = parse(body)
    assert_empty result.errors
    result.documents.fetch(0)
  end

  # Each order with the SKUs in its boxes, then all its SKUs.
  def outline(notice)
    skus = ->(part) { part[:items].map { |item| item[:sku] } }
    notice.orders.map { |order| [order[:order_number], order[:boxes].map { |box| [box[:label], skus[box]] }, skus[order]] }
  end

  def summarize(errors)
    errors.map { |error| [error.error_type, error.field_name, error.segment_type] }
  end
end
