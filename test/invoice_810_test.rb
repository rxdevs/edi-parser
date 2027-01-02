# frozen_string_literal: true

require 'test_helper'
require 'tempfile'

class Invoice810Test < Minitest::Test
  ISA = 'ISA*00*          *00*          *ZZ*SENDER         *ZZ*RECEIVER       *260101*1200*U*00401*000000001*0*P*>'
  GS = 'GS*IN*SENDER*RECEIVER*20260101*1200*77*X*004010'
  BIG = 'BIG*20260115*INV001**PO001***DI'
  LINE = 'IT1*1*2*EA*10.50**VN*SKU1*N4*00000000001'
  NAME = 'PID*F****PRODUCT ONE'
  TDS = 'TDS*2100'

  # Reading values

  def test_reads_an_invoice
    invoice = only_invoice(
      BIG, 'REF*IT*ACCT1', 'N1*RE*SELLER*11*DEA0', 'N1*ST*BUYER*11*DEA1', 'ITD*01*3****20260214',
      LINE, NAME, TDS, 'CTT*1'
    )

    assert_equal({ invoice_number: 'INV001', invoice_date: Date.new(2026, 1, 15), order_number: 'PO001',
                   type_code: 'DI', customer_account: 'ACCT1', ship_to_dea: 'DEA1',
                   due_date: Date.new(2026, 2, 14) }, invoice.header)
    assert_equal [{ position: 1, line_number: '1', sku: 'SKU1', ndc: '00000000001', upc: nil, name: 'PRODUCT ONE',
                    quantity: BigDecimal('2'), unit: 'EA', price: BigDecimal('10.50'), charges: [], taxes: [],
                    codes: [%w[VN SKU1], %w[N4 00000000001]], errors: [] }], invoice.items
    assert_equal({ total: BigDecimal('21'), line_count: 1, charges: [], taxes: [] }, invoice.summary)
    assert_equal 1, invoice.position
    assert_equal '0001', invoice.control_number
    assert_predicate invoice, :success?
  end

  def test_amounts_are_exact
    invoice = only_invoice(BIG, 'IT1**3*EA*.1**VN*A', 'TDS*30')

    assert_instance_of BigDecimal, invoice.items[0][:price]
    assert_equal invoice.summary[:total], invoice.items[0][:price] * invoice.items[0][:quantity]
  end

  def test_missing_values_are_nil_without_an_error
    invoice = only_invoice('BIG*20260115*INV001', 'IT1**1*EA*5')

    assert_nil invoice.header[:order_number]
    assert_nil invoice.header[:customer_account]
    assert_nil invoice.items[0][:sku]
    assert_nil invoice.summary[:total]
    assert_nil invoice.summary[:line_count]
    assert_predicate invoice, :success?
  end

  def test_first_value_wins_when_a_segment_repeats
    invoice = only_invoice(BIG, 'REF*IT*FIRST', 'REF*IT*SECOND', LINE)

    assert_equal 'FIRST', invoice.header[:customer_account]
  end

  def test_ship_to_number_that_is_not_a_dea_is_ignored
    assert_nil only_invoice(BIG, 'N1*ST*BUYER*91*ACCT1', LINE).header[:ship_to_dea]
  end

  def test_first_code_in_the_list_wins_whatever_the_order_in_the_file
    items = only_invoice(BIG, 'IT1**1*EA*5**VC*CATALOG*VN*ITEM', 'IT1**1*EA*5**VN**VC*CATALOG').items

    assert_equal(%w[ITEM CATALOG], items.map { |item| item[:sku] })
  end

  def test_unit_or_value_that_looks_like_a_code_is_not_one
    item = only_invoice(BIG, 'IT1*1*5*UN*22.15**VN*UP*N4*00000000001').items[0]

    assert_equal ['UP', nil, 'UN'], item.values_at(:sku, :upc, :unit)
  end

  def test_codes_keep_repeats_and_skip_gaps
    item = only_invoice(BIG, 'IT1*1*5*EA*1**ND*111*VN*222***ND*333').items[0]

    assert_equal [%w[ND 111], %w[VN 222], %w[ND 333]], item[:codes]
    assert_equal '111', item[:ndc]
  end

  def test_line_with_only_a_upc
    item = only_invoice(BIG, 'IT1**1*EA*5**UI*300000000001').items[0]

    assert_equal [nil, nil, '300000000001'], item.values_at(:sku, :ndc, :upc)
  end

  # Lines are never merged, skipped or mixed up

  def test_keeps_repeated_and_zero_lines_with_their_positions
    invoice = only_invoice(
      BIG, 'IT1**1*EA*5**VN*A', 'IT1**0*EA*0**VN*B', 'IT1**1*EA*7**VN*A', 'TDS*1200', 'CTT*3'
    )

    assert_equal([[1, 'A', 1, 5], [2, 'B', 0, 0], [3, 'A', 1, 7]],
                 invoice.items.map { |item| item.values_at(:position, :sku, :quantity, :price) })
    assert_predicate invoice, :success?
  end

  def test_printed_line_number_is_kept_as_text_and_is_not_the_position
    items = only_invoice(BIG, 'IT1*008*1*EA*5', 'IT1**1*EA*5').items

    assert_equal([[1, '008'], [2, nil]], items.map { |item| item.values_at(:position, :line_number) })
  end

  def test_name_stays_with_its_own_line
    items = only_invoice(BIG, 'IT1**1*EA*5**VN*A', 'IT1**1*EA*5**VN*B', NAME).items

    assert_equal([nil, 'PRODUCT ONE'], items.map { |item| item[:name] })
  end

  def test_segments_on_a_line_do_not_change_the_header
    invoice = only_invoice(BIG, LINE, 'REF*IT*LINEREF', 'N1*ST*OTHER*11*DEA9', TDS)

    assert_equal [nil, nil], invoice.header.values_at(:customer_account, :ship_to_dea)
  end

  # Charges and tax

  def test_line_charge_stays_with_its_line_and_a_later_one_belongs_to_the_invoice
    invoice = only_invoice(
      BIG, LINE, 'SAC*A*C310***150', 'IT1**1*EA*5**VN*B', TDS, 'SAC*C*D240***250**********FREIGHT'
    )

    assert_equal([[{ type: 'A', code: 'C310', amount: BigDecimal('1.5'), description: nil }], []],
                 invoice.items.map { |item| item[:charges] })
    assert_equal [{ type: 'C', code: 'D240', amount: BigDecimal('2.5'), description: 'FREIGHT' }],
                 invoice.summary[:charges]
  end

  def test_charge_before_the_first_line_belongs_to_the_invoice
    invoice = only_invoice(BIG, 'SAC*C*D240***250', LINE, TDS)

    assert_equal 1, invoice.summary[:charges].size
    assert_empty invoice.items[0][:charges]
  end

  def test_invoice_without_a_total
    invoice = only_invoice(BIG, LINE, 'CTT*1', 'SAC*C*D240***250')

    assert_nil invoice.summary[:total]
    assert_empty invoice.items[0][:charges]
    assert_equal 1, invoice.summary[:charges].size
  end

  def test_carrier_segment_inside_a_line_does_not_end_the_line
    charge = 'SAC*A*C310***150'
    invoice = only_invoice(BIG, LINE, 'CAD*M', charge, LINE, 'CAD*M', charge, TDS, 'CAD*M', charge)

    assert_equal([1, 1], invoice.items.map { |item| item[:charges].size })
    assert_equal 1, invoice.summary[:charges].size
  end

  def test_lines_charges_and_tax_add_up_to_the_total
    invoice = only_invoice(BIG, LINE, 'TDS*2473', 'TXI*LS*1.23', 'SAC*C*D240***250')
    parts = invoice.items.sum { |item| item[:quantity] * item[:price] } +
            invoice.summary[:charges].sum { |charge| charge[:amount] } + invoice.summary[:taxes].sum { |tax| tax[:amount] }

    assert_equal [{ type: 'LS', amount: BigDecimal('1.23') }], invoice.summary[:taxes]
    assert_equal invoice.summary[:total], parts
  end

  def test_tax_on_a_line_stays_with_the_line
    invoice = only_invoice(BIG, LINE, 'TXI*LS*.50', TDS)

    assert_equal [{ type: 'LS', amount: BigDecimal('0.5') }], invoice.items[0][:taxes]
    assert_empty invoice.summary[:taxes]
  end

  def test_credit_keeps_its_type_and_amounts_as_printed
    { LINE => 2, 'IT1*1*-2*EA*10.50**VN*SKU1' => -2 }.each do |line, quantity|
      invoice = only_invoice('BIG*20260115*INV001*****CR', line, "TDS*#{quantity * 1050}")

      assert_equal 'CR', invoice.header[:type_code]
      assert_equal [quantity, BigDecimal('10.5')], invoice.items[0].values_at(:quantity, :price)
      assert_equal quantity * BigDecimal('10.5'), invoice.summary[:total]
    end
  end

  def test_number_shapes
    items = only_invoice(BIG, 'IT1**1*EA*.5', 'IT1**1*EA*5.', 'IT1**1*EA*005.10').items

    assert_equal([BigDecimal('0.5'), BigDecimal('5'), BigDecimal('5.1')], items.map { |item| item[:price] })
  end

  # Values that can't be read

  def test_unreadable_values_are_nil_with_an_error
    { 'IT1**1e3*EA*5' => :quantity, 'IT1**NaN*EA*5' => :quantity, 'IT1**1*EA*1_000' => :price,
      'IT1**1*EA*5,00' => :price }.each do |line, field|
      invoice = only_invoice(BIG, line, TDS)

      assert_nil invoice.items[0][field], line
      assert_equal [[:invalid_format, field, 'IT1']], summarize(invoice.errors), line
    end
  end

  def test_total_with_a_decimal_point_is_unreadable_because_it_is_in_cents
    invoice = only_invoice(BIG, LINE, 'TDS*21.00')

    assert_nil invoice.summary[:total]
    assert_equal [[:invalid_format, :total, 'TDS']], summarize(invoice.errors)
  end

  def test_invalid_dates
    %w[20260231 2026041 00000000 260115].each do |date|
      invoice = only_invoice("BIG*#{date}*INV001", LINE, TDS)

      assert_nil invoice.header[:invoice_date], date
      assert_equal [[:invalid_format, :invoice_date, 'BIG']], summarize(invoice.errors), date
    end
  end

  def test_error_says_where_but_never_what_the_file_says
    error = only_invoice(BIG, 'IT1**1*EA*SECRET').errors.first

    assert_equal({ field: :price, type: :invalid_format, message: "Can't read price in IT1", line: 5,
                   segment_type: 'IT1' }, error.to_h)
  end

  # Several invoices in one file

  def test_several_invoices
    result = parse(invoice(BIG, LINE), invoice('BIG*20260116*INV002', LINE, LINE, number: '0002'))

    assert_equal([[1, '0001', 'INV001', 1], [2, '0002', 'INV002', 2]], result.documents.map do |document|
      [document.position, document.control_number, document.header[:invoice_number], document.items.size]
    end)
    assert_predicate result, :success?
  end

  def test_invoice_without_its_end_does_not_swallow_the_next_one
    lines = %w[A B C].map { |sku| "IT1**1*EA*5**VN*#{sku}" }
    result = parse(invoice('BIG*20260115*ONE', lines[0]), invoice('BIG*20260115*TWO', lines[1], number: '0002', close: nil),
                   invoice('BIG*20260115*THREE', lines[2], number: '0003'))

    assert_equal([[1, 'ONE', %w[A], true], [2, 'TWO', %w[B], false], [3, 'THREE', %w[C], true]], result.documents.map do |document|
      [document.position, document.header[:invoice_number], document.items.map { |item| item[:sku] }, document.success?]
    end)
    assert_equal [[:missing_segment, nil, 'SE']], summarize(result.documents[1].errors)
    assert_equal '[missing_segment] SE segment not found (SE)', result.documents[1].errors[0].to_s
    assert_empty result.errors
    refute_predicate result, :success?
  end

  def test_file_that_stops_partway
    result = parse(invoice(BIG, LINE), invoice(BIG, LINE, number: '0002', close: nil), group_end: nil, file_end: nil)

    assert_equal [true, false], result.documents.map(&:success?)
    assert_equal [[:missing_segment, nil, 'GE'], [:missing_segment, nil, 'IEA']], summarize(result.errors)
  end

  def test_file_that_stops_inside_a_line
    result = parse_content([ISA, GS, *invoice(BIG, LINE), 'ST*810*0002', BIG, 'IT1*1*2*EA*10'].join('~'))

    assert_equal [true, false], result.documents.map(&:success?)
    assert_equal(%w[GE IEA], result.errors.map(&:segment_type))
  end

  def test_file_that_stops_between_two_invoices
    result = parse(invoice(BIG, LINE), group_end: nil, file_end: nil)

    assert_predicate result.documents[0], :success?
    refute_predicate result, :success?
  end

  def test_hands_over_each_invoice_before_reading_the_next
    with_file([ISA, GS, *invoice(BIG, LINE)].map { |segment| "#{segment}~" }.join) do |path|
      rest = [*invoice('BIG*20260116*INV002', LINE, number: '0002'), 'GE*2*77', 'IEA*1*000000001']
      numbers = []
      errors = EdiScanner::Invoice810.new.each_document(path) do |document|
        File.write(path, rest.map { |segment| "#{segment}~" }.join, mode: 'a') if numbers.empty?
        numbers << document.header[:invoice_number]
      end

      assert_equal %w[INV001 INV002], numbers
      assert_empty errors
    end
  end

  # One item at a time

  def test_each_item_gives_the_same_items_with_their_header
    documents = [invoice(BIG, LINE, NAME, 'SAC*A*C310***150', LINE, TDS, 'CTT*2'), invoice('BIG*20260116*INV002', LINE, number: '0002')]
    with_file([ISA, GS, *documents.flatten, 'GE*2*77', 'IEA*1*000000001'].map { |segment| "#{segment}~" }.join) do |path|
      read = []
      errors = EdiScanner::Invoice810.new.each_item(path) { |item, header| read << [header[:invoice_number], item] }
      parsed = EdiScanner::Invoice810.new.parse(path).documents

      assert_equal(parsed.flat_map { |document| document.items.map { |item| [document.header[:invoice_number], item] } }, read)
      assert_equal 3, read.size
      assert_empty errors
    end
  end

  def test_hands_over_each_item_before_reading_the_next
    with_file([ISA, GS, 'ST*810*0001', BIG, LINE, NAME, 'IT1*2*1*EA*5'].map { |segment| "#{segment}~" }.join) do |path|
      rest = ['IT1*3*1*EA*5', TDS, 'CTT*3', 'SE*9*0001', 'GE*1*77', 'IEA*1*000000001']
      lines = []
      errors = EdiScanner::Invoice810.new.each_item(path) do |item|
        File.write(path, rest.map { |segment| "#{segment}~" }.join, mode: 'a') if lines.empty?
        lines << [item[:line_number], item[:name]]
      end

      assert_equal [['1', 'PRODUCT ONE'], ['2', nil], ['3', nil]], lines
      assert_empty errors
    end
  end

  def test_each_item_returns_every_problem_at_the_end
    with_file([ISA, GS, 'ST*810*0001', BIG, 'IT1*1*X*EA*5', 'CTT*2'].map { |segment| "#{segment}~" }.join) do |path|
      errors = EdiScanner::Invoice810.new.each_item(path) { |item| assert_nil item[:quantity] }

      assert_equal [[:missing_segment, nil, 'SE'], [:invalid_format, :quantity, 'IT1'], [:line_count_mismatch, nil, 'CTT'],
                    [:missing_segment, nil, 'GE'], [:missing_segment, nil, 'IEA']], summarize(errors)
    end
  end

  def test_each_item_refuses_another_type
    with_file([ISA, GS, 'ST*855*0001', 'SE*2*0001'].map { |segment| "#{segment}~" }.join) do |path|
      assert_raises(EdiScanner::WrongDocumentTypeError) { EdiScanner::Invoice810.new.each_item(path) { flunk } }
    end
  end

  # Counts and control numbers

  def test_wrong_counts
    document = parse(invoice(BIG, LINE, 'CTT*2')).documents[0]
    assert_equal({ type: :line_count_mismatch, message: 'CTT says 2, read 1', line: 6, segment_type: 'CTT',
                   expected: 2, actual: 1 }, document.errors.first.to_h)

    document = parse(invoice(BIG, LINE, close: 'SE*9*0001')).documents[0]
    assert_equal [[:segment_count_mismatch, nil, 'SE']], summarize(document.errors)
    assert_equal [9, 4], [document.errors[0].expected, document.errors[0].actual]

    result = parse(invoice(BIG, LINE), group_end: 'GE*2*77', file_end: 'IEA*3*000000001')
    assert_equal [[:document_count_mismatch, nil, 'GE'], [:group_count_mismatch, nil, 'IEA']], summarize(result.errors)
  end

  def test_unreadable_count_is_a_mismatch
    %w[SE*X*0001 SE*0_4*0001 SE**0001].each do |close|
      errors = parse(invoice(BIG, LINE, close: close)).documents[0].errors

      assert_equal [[:segment_count_mismatch, nil, 'SE']], summarize(errors), close
    end
  end

  def test_wrong_control_numbers
    document = parse(invoice(BIG, LINE, close: 'SE*4*1')).documents[0]
    assert_equal [[:control_number_mismatch, nil, 'SE']], summarize(document.errors)
    assert_equal %w[0001 1], [document.errors[0].expected, document.errors[0].actual]

    result = parse(invoice(BIG, LINE), group_end: 'GE*1*78', file_end: 'IEA*1*000000002')
    assert_equal [[:control_number_mismatch, nil, 'GE'], [:control_number_mismatch, nil, 'IEA']], summarize(result.errors)
    assert_predicate result.documents[0], :success?
  end

  def test_missing_control_numbers
    result = parse_segments([ISA, 'GS*IN', 'ST*810', BIG, LINE, 'SE*4', 'GE*1', 'IEA*1*000000001'])

    assert_equal [[:control_number_mismatch, nil, 'SE']], summarize(result.documents[0].errors)
    assert_equal [[:control_number_mismatch, nil, 'GE']], summarize(result.errors)
  end

  def test_invoice_outside_a_group_is_reported
    complete = [ISA, GS, *invoice(BIG, LINE), 'GE*1*77', 'IEA*1*000000001']
    result = parse_segments([*complete, *invoice('BIG*20260116*INV002', LINE, number: '0002')])

    assert_equal(%w[INV001 INV002], result.documents.map { |document| document.header[:invoice_number] })
    assert_equal [[:missing_segment, nil, 'GS']], summarize(result.errors)
  end

  def test_joined_file_with_other_separators_is_reported
    complete = [ISA, GS, *invoice(BIG, LINE), 'GE*1*77', 'IEA*1*000000001'].map { |segment| "#{segment}~" }.join
    result = parse_content(complete + complete.tr('*', '|'))

    assert_equal 1, result.documents.size
    assert_equal [[:unread_segment, nil, nil]], summarize(result.errors)
    assert_equal 9, result.errors[0].line_number
    refute_predicate parse_content(complete + complete.tr('~', "\n")), :success?
  end

  def test_file_that_stops_as_a_second_one_starts
    complete = [ISA, GS, *invoice(BIG, LINE), 'GE*1*77', 'IEA*1*000000001'].map { |segment| "#{segment}~" }.join

    assert_predicate parse_content(complete), :success?
    ['IS', '*IT1*1*2~'].each do |rest|
      assert_equal [[:unread_segment, nil, nil]], summarize(parse_content(complete + rest).errors), rest
    end
    assert_predicate parse_content("#{complete}\r\n~\n"), :success?
  end

  def test_several_groups_and_interchanges
    group = [GS, *invoice(BIG, LINE), 'GE*1*77']
    result = parse_segments([ISA, *group, *group, 'IEA*2*000000001', ISA, *group, 'IEA*1*000000001'])

    assert_equal [1, 2, 3], result.documents.map(&:position)
    assert_predicate result, :success?
  end

  def test_end_without_a_start_is_reported
    result = parse_segments([ISA, GS, BIG, LINE, 'SE*4*0001', 'GE*1*77', 'IEA*1*000000001'])

    assert_empty result.documents
    assert_equal [[:unread_segment, nil, nil], [:missing_segment, nil, 'ST'], [:document_count_mismatch, nil, 'GE'],
                  [:missing_segment, nil, 'ST']], summarize(result.errors)
  end

  def test_lines_between_two_invoices_are_reported_once_for_each_place
    result = parse_segments([ISA, GS, LINE, *invoice(BIG, LINE), LINE, NAME, *invoice(BIG, LINE, number: '0002'), LINE, 'GE*2*77', 'IEA*1*000000001'])

    assert_equal([1, 1], result.documents.map { |document| document.items.size })
    assert_equal([[:unread_segment, 3], [:unread_segment, 8], [:unread_segment, 14]], result.errors.map { |error| [error.error_type, error.line_number] })
  end

  def test_a_line_after_a_group_is_reported
    result = parse_segments([ISA, GS, *invoice(BIG, LINE), 'GE*1*77', LINE, 'IEA*1*000000001'])

    assert_equal([[:unread_segment, 8]], result.errors.map { |error| [error.error_type, error.line_number] })
  end

  # The standard allows a TA1 there, which says that an earlier file has arrived.
  def test_only_a_ta1_can_be_between_the_isa_and_the_gs
    with_line = ->(line) { parse_segments([ISA, line, GS, *invoice(BIG, LINE), 'GE*1*77', 'IEA*1*000000001']) }

    assert_predicate with_line['TA1*000000001*270101*1200*A*000'], :success?
    assert_equal [[:unread_segment, nil, nil]], summarize(with_line[LINE].errors)
  end

  # Files that are not an 810

  def test_wrong_file_type
    error = assert_raises(EdiScanner::WrongDocumentTypeError) { parse(invoice('BAK*00', type: '855')) }

    assert_equal 'expected 810, file has 855', error.message
  end

  def test_file_that_stops_inside_its_type_is_cut_off_not_another_type
    ['ST', 'ST*81'].each do |segment|
      result = parse_segments([ISA, GS, segment])

      assert_empty result.documents, segment
      assert_equal(%w[ST GE IEA], result.errors.map(&:segment_type), segment)
    end
  end

  def test_another_type_among_invoices_is_reported_and_keeps_its_position
    result = parse(invoice(BIG, LINE), invoice('BAK*00', type: '855', number: '0002'), invoice(BIG, LINE, number: '0003'))

    assert_equal [1, 3], result.documents.map(&:position)
    assert_equal [[:wrong_document_type, nil, 'ST']], summarize(result.errors)
  end

  def test_file_without_documents
    assert_equal [[:missing_segment, nil, 'ST']], summarize(parse.errors)
    assert_equal [[:missing_segment, nil, 'ST']], summarize(parse_segments([]).errors)
  end

  # How the file is written

  def test_segment_endings
    ['~', "~\n", "\n", "\r\n"].each do |ending|
      result = parse(invoice(BIG, LINE, NAME, TDS, 'CTT*1'), ending: ending)

      assert_predicate result, :success?, ending.inspect
      assert_equal 'PRODUCT ONE', result.documents[0].items[0][:name], ending.inspect
      assert_equal 21, result.documents[0].summary[:total], ending.inspect
    end
  end

  def test_other_separators
    segments = [ISA, GS, *invoice(BIG, LINE, TDS), 'GE*1*77', 'IEA*1*000000001']
    result = parse_content(segments.map { |segment| "#{segment.tr('*', '|')}\x1C" }.join)

    assert_equal 'SKU1', result.documents[0].items[0][:sku]
    assert_predicate result, :success?
  end

  def test_number_with_an_invalid_byte_is_unreadable
    invoice = only_invoice(BIG, LINE, "TDS*1\xFF00")

    assert_nil invoice.summary[:total]
    assert_equal [[:invalid_format, :total, 'TDS']], summarize(invoice.errors)
  end

  def test_identifier_with_an_invalid_byte_is_unreadable
    invoice = only_invoice(BIG, "IT1**1*EA*5**VN*12\xFF34", TDS)

    assert_nil invoice.items[0][:sku]
    assert_equal [[:invalid_format, :codes, 'IT1'], [:invalid_format, :sku, 'IT1']], summarize(invoice.errors)
  end

  def test_damaged_code_that_is_not_the_sku_is_reported
    invoice = only_invoice(BIG, "IT1**1*EA*5**VN*GOOD*VC*12\xFF34", TDS)

    assert_equal 'GOOD', invoice.items[0][:sku]
    assert_equal [[:invalid_format, :codes, 'IT1']], summarize(invoice.errors)
  end

  def test_segment_with_an_unreadable_id_is_reported
    ["IT\xFF1*1*2*EA*5", "S\xFFAC*C*D240***250", '*IT1*1*2*EA*5'].each do |segment|
      result = parse(invoice(BIG, segment, TDS), invoice(BIG, LINE, number: '0002'))

      assert_equal [[:unread_segment, nil, nil]], summarize(result.documents[0].errors), segment.inspect
      assert_predicate result.documents[1], :success?, segment.inspect
    end
  end

  # After the total there is no next item that the lines could belong to.
  def test_only_the_summary_goes_on_after_a_damaged_line
    invoice = only_invoice(BIG, "IT\xFF1*1*2*EA*5", 'SAC*C*D240***250', LINE, TDS, "C\xFFTT*1", 'SAC*C*D240***300')

    assert_equal ['INV001', 1, [3]], [invoice.header[:invoice_number], invoice.items.size, invoice.summary[:charges].map { |charge| charge[:amount] }]
    assert_equal [%i[unread_segment] * 2, []], [invoice.errors.map(&:error_type), invoice.items[0][:errors]]
  end

  # Plain text is read in a faster way. The result must not show which way it was.
  def test_every_text_is_utf8
    items = only_invoice(BIG, LINE, 'PID*F**** PLAIN ', "IT1**1*EA*5**VN*SKU2*ZZ* \u00B5 ", "PID*F**** 5 \u00B5g ").items
    texts = items.flat_map { |item| [item[:sku], item[:name], *item[:codes].flatten] }

    assert_equal(['PLAIN', "5 \u00B5g", "\u00B5"], [items[0][:name], items[1][:name], items[1][:codes].to_h['ZZ']])
    assert_equal [Encoding::UTF_8], texts.map(&:encoding).uniq
  end

  def test_separators_that_are_not_plain_text
    segments = [ISA, GS, *invoice(BIG, LINE, "PID*F****5 \u00B5g", TDS), 'GE*1*77', 'IEA*1*000000001']
    result = parse_content(segments.map { |segment| segment.b.tr('*', "\xA7".b) + "\xB6".b }.join)

    assert_equal ['SKU1', "5 \u00B5g"], result.documents[0].items[0].values_at(:sku, :name)
    assert_predicate result, :success?
  end

  # With a damaged separator, the rest of the file looks like one segment. That must not end up in memory.
  def test_a_segment_that_is_too_long_is_skipped_and_reported
    invoice = only_invoice(BIG, LINE, "PID*F****#{'A' * 99_000}", LINE, "PID*F****#{'A' * 350_000}", NAME, 'IT1**1*EA*X**VN*SKU3', TDS)

    assert_equal([99_000, nil, nil], invoice.items.map { |item| item[:name]&.size })
    assert_equal([[:unread_segment, 8], [:invalid_format, 10]], invoice.errors.map { |error| [error.error_type, error.line_number] })
    assert_equal 21, invoice.summary[:total]
  end

  def test_a_file_with_a_damaged_separator_is_reported
    segments = [GS, *invoice(BIG, *[LINE] * 10_000), 'GE*1*77', 'IEA*1*000000001']
    result = parse_content("#{ISA}~#{segments.join("\n")}")

    assert_empty result.documents
    assert_equal [[:unread_segment, nil, nil], [:missing_segment, nil, 'IEA'], [:missing_segment, nil, 'ST']], summarize(result.errors)
  end

  def test_keeps_utf8_text_and_drops_invalid_bytes
    items = only_invoice(BIG, LINE, "PID*F****100 \u00B5g", LINE, "PID*F****100 \xB5g", LINE, "PID*F****\xB5 100 \xB5").items

    assert_equal(["100 \u00B5g", '100 g', '100'], items.map { |item| item[:name] })
  end

  private

  def invoice(*body, number: '0001', type: '810', close: "SE*#{body.size + 2}*#{number}")
    ["ST*#{type}*#{number}", *body, close].compact
  end

  def parse(*documents, ending: '~', group_end: "GE*#{documents.size}*77", file_end: 'IEA*1*000000001')
    parse_segments([ISA, GS, *documents.flatten, group_end, file_end].compact, ending: ending)
  end

  def parse_segments(segments, ending: '~')
    parse_content(segments.map { |segment| segment.b + ending.b }.join)
  end

  def parse_content(content)
    with_file(content) { |path| EdiScanner::Invoice810.new.parse(path) }
  end

  def with_file(content)
    Tempfile.create('invoice') do |file|
      file.binmode
      file.write(content)
      file.close
      yield file.path
    end
  end

  def only_invoice(*body)
    result = parse(invoice(*body))
    assert_empty result.errors
    assert_equal 1, result.documents.size
    result.documents[0]
  end

  def summarize(errors)
    errors.map { |error| [error.error_type, error.field_name, error.segment_type] }
  end
end
