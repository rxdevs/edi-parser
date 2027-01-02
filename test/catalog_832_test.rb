# frozen_string_literal: true

require 'test_helper'

# The checks every type shares, such as control numbers, are in invoice_810_test.rb.
class Catalog832Test < Minitest::Test
  include TestHelper

  BCT = 'BCT*PC*********04'
  BUYER = ['N1*BY*SHOP*92*SHOP1', 'N3*1 STREET', 'REF*11*ACCOUNT1'].freeze
  LINE = 'LIN**VC*SKU1*N4*00000000001*UP*000000000012'
  PRICE = 'CTP**INV*10.50'

  def test_reads_a_catalog
    catalog = only_catalog(BCT, BUYER, LINE, 'REF*Q1**CONTRACT*A>B', 'PID*F*08***PRODUCT ONE', 'PO4*1*2.5*ML', 'CTP**AWP*12', PRICE,
                           'N9*ZZ*40', 'DTM*036*20270131', 'N1*SU*MAKER', 'CTT*1')

    assert_equal({ catalog_type: 'PC', purpose: '04', customer_account: 'SHOP1',
                   parties: [{ role: 'BY', account_number: 'ACCOUNT1' }] }, catalog.header)
    assert_equal [{ position: 1, sku: 'SKU1', ndc: '00000000001', upc: '000000000012', name: 'PRODUCT ONE', price: BigDecimal('10.5'),
                    quantity: BigDecimal(40), expiration_date: Date.new(2027, 1, 31), manufacturer: 'MAKER',
                    prices: [{ type: 'AWP', amount: BigDecimal(12) }, { type: 'INV', amount: BigDecimal('10.5') }],
                    packs: [{ size: '2.5', unit: 'ML' }],
                    descriptions: [{ type: 'F', code: '08', text: 'PRODUCT ONE' }],
                    references: [{ type: 'Q1', value: nil, description: 'CONTRACT', details: 'A>B' }],
                    codes: [%w[VC SKU1], %w[N4 00000000001], %w[UP 000000000012]], errors: [] }], catalog.items
    assert_equal({ line_count: 1 }, catalog.summary)
    assert_predicate catalog, :success?
  end

  def test_other_codes_that_the_defaults_accept
    items = only_catalog(BCT, 'LIN**ND*00000000002*UN*000000000013', 'DTM*208*20270228', 'N1*MF*MAKER', 'LIN**UP*1*UI*2').items

    assert_equal ['00000000002', '000000000013', Date.new(2027, 2, 28), 'MAKER'],
                 items[0].values_at(:ndc, :upc, :expiration_date, :manufacturer)
    assert_equal '2', items[1][:upc]
  end

  # Another price must never look like the invoice price.
  def test_only_the_invoice_price_is_the_price
    item = only_catalog(BCT, LINE, 'CTP**AWP*12', 'DTM*007*20270101', 'N9*XX*5', 'N1*ST*OTHER').items[0]

    assert_equal [nil, nil, nil, nil], item.values_at(:price, :expiration_date, :quantity, :manufacturer)
    assert_equal [{ type: 'AWP', amount: BigDecimal(12) }], item[:prices]
  end

  def test_each_item_keeps_its_own_rows
    items = only_catalog(BCT, LINE, 'PID*F****ONE', 'PID*S****TWO', PRICE, LINE, LINE, 'PID*F****THREE').items

    assert_equal([%w[ONE TWO], [], %w[THREE]], items.map { |item| item[:descriptions].map { |row| row[:text] } })
    assert_equal(['ONE', nil, 'THREE'], items.map { |item| item[:name] })
    assert_equal([1, 0, 0], items.map { |item| item[:prices].size })
  end

  def test_an_account_number_belongs_to_the_company_above_it
    parties = only_catalog(BCT, 'REF*11*NOBODY', 'N1*VN*VENDOR', 'REF*11*VENDORS', BUYER, 'REF*11*SECOND', 'N1*ST*SHIP TO').header[:parties]

    assert_equal([%w[VN VENDORS], %w[BY ACCOUNT1], ['ST', nil]], parties.map { |party| party.values_at(:role, :account_number) })
  end

  # A company holds only the lines after its N1 that describe it. Any other line ends it.
  def test_a_company_ends_at_a_line_that_is_not_its_own
    parties = only_catalog(BCT, 'N1*BY*SHOP', 'DTM*007*20270101', 'REF*11*LATER', LINE, 'REF*11*ITEM').header[:parties]

    assert_equal [{ role: 'BY', account_number: nil }], parties
  end

  def test_a_line_of_a_company_can_also_be_a_header_field
    parser = EdiScanner::Catalog832.new(header: { customer_account: { segment: 'REF', index: 2, qualifier: { index: 1, value: '11' } } })
    header = parse_documents(parser, [BCT, BUYER, LINE]).documents[0].header

    assert_equal %w[ACCOUNT1 ACCOUNT1], [header[:customer_account], header[:parties][0][:account_number]]
  end

  def test_a_company_field_can_move_within_the_company_only
    parser = EdiScanner::Catalog832.new(party: { account_number: { segment: 'N3', index: 1 } })
    error = assert_raises(EdiScanner::ConfigurationError) do
      EdiScanner::Catalog832.new(party: { account_number: { segment: 'DTM', index: 1 } })
    end

    assert_equal '1 STREET', parse_documents(parser, [BCT, BUYER, LINE]).documents[0].header[:parties][0][:account_number]
    assert_equal 'All party fields must come from N1, N2, N3, N4, REF, PER, not N1 and DTM', error.message
  end

  def test_a_company_starts_at_its_n1_also_when_its_fields_move
    parser = EdiScanner::Catalog832.new(party: { role: { segment: 'N3', index: 1 } })

    assert_equal [{ role: '1 STREET', account_number: 'ACCOUNT1' }],
                 parse_documents(parser, [BCT, BUYER, LINE]).documents[0].header[:parties]
  end

  # One file can hold the catalogs of several customers. Nothing of one may reach the next.
  def test_each_item_comes_with_the_header_of_its_own_catalog
    read = []
    with_documents('832', [[BCT, BUYER, LINE, LINE], [BCT, 'N1*BY*OTHER*92*SHOP2', LINE], [BCT, LINE]]) do |path|
      assert_empty EdiScanner::Catalog832.new.each_item(path) { |item, header| read << [header[:customer_account], item[:position]] }
    end

    assert_equal [['SHOP1', 1], ['SHOP1', 2], ['SHOP2', 1], [nil, 1]], read
  end

  # There is no item to come with, so only the document shows that this catalog was there.
  def test_a_catalog_without_items
    with_documents('832', [[BCT, BUYER, 'CTT*0']]) do |path|
      assert_empty EdiScanner::Catalog832.new.to_enum(:each_item, path).to_a
      catalog = EdiScanner::Catalog832.new.parse(path).documents.first

      assert_equal ['SHOP1', [], true], [catalog.header[:customer_account], catalog.items, catalog.success?]
    end
  end

  # An import makes a job from the header, loads the items in batches, and finishes the job.
  def test_reads_one_catalog_at_a_time
    log = []
    with_documents('832', [[BCT, BUYER, LINE, LINE, LINE, 'CTT*3'], [BCT, 'N1*BY*OTHER*92*SHOP2', 'CTT*0'], [BCT, LINE]]) do |path|
      errors = EdiScanner::Catalog832.new.each_document(path, stream: true) do |catalog|
        batches = catalog.items.each_slice(2).map { |items| items.map { |item| item[:position] } }
        log << [catalog.position, catalog.header[:customer_account], batches, catalog.summary[:line_count], catalog.success?]
      end

      assert_empty errors
    end

    assert_equal [[1, 'SHOP1', [[1, 2], [3]], 3, true], [2, 'SHOP2', [], 0, true], [3, nil, [[1]], nil, true]], log
  end

  # A full catalog replaces the old one, so a job must know that its catalog was cut off before it finishes.
  def test_a_cut_off_catalog_is_known_before_the_next_one
    log = []
    cut = [BCT, LINE, 'CTP**INV*X', 'ST*832*0', BCT, LINE]
    with_documents('832', [cut, [BCT, LINE]]) do |path|
      EdiScanner::Catalog832.new.each_document(path, stream: true) do |catalog|
        log << [catalog.errors, catalog.success?, catalog.items.map { |item| item[:errors].size }, catalog.errors.map(&:error_type)]
      end
    end

    assert_equal [[nil, false, [2], %i[missing_segment invalid_format invalid_format]], [nil, false, [0], [:segment_count_mismatch]],
                  [nil, false, [0], []]], log
  end

  def test_an_application_can_stop_halfway_in_a_catalog
    log = []
    with_documents('832', [[BCT, BUYER, LINE, LINE, LINE], [BCT, LINE], [BCT, LINE, LINE]]) do |path|
      errors = EdiScanner::Catalog832.new.each_document(path, stream: true) do |catalog|
        first = catalog.items.first unless catalog.position == 2
        log << [catalog.position, first && first[:position], catalog.errors, catalog.success?]
      end

      assert_empty errors
    end

    assert_equal [[1, 1, nil, false], [2, nil, nil, false], [3, 1, nil, false]], log
  end

  def test_streamed_items_come_once_and_go_on_where_the_last_call_stopped
    with_documents('832', [[BCT, LINE, LINE, LINE]]) do |path|
      EdiScanner::Catalog832.new.each_document(path, stream: true) do |catalog|
        assert_equal([[1], [2, 3], []], [catalog.items.first(1), catalog.items.to_a, catalog.items.to_a].map { |items| items.map { |item| item[:position] } })
        assert_predicate catalog, :success?
      end
    end
  end

  # The file has moved on by then, so the items would be those of the next customer.
  def test_a_catalog_can_not_be_read_after_its_block
    kept = []
    with_documents('832', [[BCT, LINE, LINE], [BCT, 'LIN**VC*OTHER', LINE]]) do |path|
      EdiScanner::Catalog832.new.each_document(path, stream: true) do |catalog|
        kept << catalog
        assert_raises(EdiScanner::Error) { kept[0].items.to_a } if kept.size == 2
      end
    end

    assert_raises(EdiScanner::Error) { kept[1].items.to_a }
  end

  def test_a_catalog_can_not_be_read_after_leaving_its_block
    with_documents('832', [[BCT, LINE, LINE]]) do |path|
      catalog = EdiScanner::Catalog832.new.to_enum(:each_document, path, stream: true).first # stops after the first one

      assert_raises(EdiScanner::Error) { catalog.items.to_a }
    end
  end

  # The second LIN is damaged. Its price must not become a price of the first product.
  def test_a_product_never_gets_the_price_of_a_damaged_one
    catalog = parse_documents(EdiScanner::Catalog832.new, [BCT, LINE, "L\xFFIN**VC*SKU2", PRICE, 'LIN**VC*SKU3', 'CTP**INV*3', 'CTT*3']).documents[0]

    assert_equal([['SKU1', nil, []], ['SKU3', BigDecimal(3), [BigDecimal(3)]]],
                 catalog.items.map { |item| [item[:sku], item[:price], item[:prices].map { |price| price[:amount] }] })
    assert_equal([%i[unread_segment], []], catalog.items.map { |item| item[:errors].map(&:error_type) })
    assert_equal(%i[unread_segment line_count_mismatch], catalog.errors.map(&:error_type))
  end

  def test_a_catalog_that_was_read_to_its_end_can_be_kept
    kept = nil
    with_documents('832', [[BCT, LINE, 'CTT*1']]) do |path|
      EdiScanner::Catalog832.new.each_document(path, stream: true) { |catalog| (kept = catalog).items.to_a }
    end

    assert_equal [[], [], { line_count: 1 }], [kept.items.to_a, kept.errors, kept.summary]
  end

  # A copy would go on reading after the block, and get the items of the next customer.
  def test_a_streamed_catalog_can_not_be_copied
    with_documents('832', [[BCT, LINE]]) do |path|
      EdiScanner::Catalog832.new.each_document(path, stream: true) do |catalog|
        %i[dup clone].each { |copy| assert_raises(TypeError) { catalog.public_send(copy) } }
      end
    end
  end

  def test_a_stop_iteration_in_a_proc_does_not_look_like_the_end_of_the_catalog
    parser = EdiScanner::Catalog832.new(item: { sku: { segment: 'LIN', after_qualifier: 'VC', transform: ->(text) { text == 'SKU2' ? raise(StopIteration) : text } } })
    with_documents('832', [[BCT, 'LIN**VC*SKU1', 'LIN**VC*SKU2', 'LIN**VC*SKU3']]) do |path|
      [-> { parser.parse(path) }, -> { parser.each_document(path, stream: true) { |catalog| catalog.items.to_a } }].each do |read|
        assert_equal 'The transform of sku raised StopIteration', assert_raises(EdiScanner::Error, &read).message
      end
    end
  end

  # An application's own StopIteration must not look like the end of the catalog.
  def test_an_error_in_the_application_is_raised
    with_documents('832', [[BCT, LINE, LINE]]) do |path|
      assert_raises(StopIteration) do
        EdiScanner::Catalog832.new.each_document(path, stream: true) { |catalog| catalog.items.each { [].each.next } }
      end
    end
  end

  # Some vendors name the customer only in the ISA.
  def test_customer_account_from_the_isa
    parser = EdiScanner::Catalog832.new(header: { customer_account: { segment: 'ISA', index: 8 } })

    assert_equal(%w[RECEIVER RECEIVER], parse_documents(parser, [BCT, BUYER, LINE], [BCT, LINE]).documents.map { |c| c.header[:customer_account] })
  end

  # So an application that needs only the header can stop there.
  def test_the_header_is_complete_at_the_first_item
    with_documents('832', [[BCT, BUYER, LINE, LINE]]) do |path|
      item, header = EdiScanner::Catalog832.new.to_enum(:each_item, path).first

      assert_equal [1, 'SHOP1', 'ACCOUNT1'], [item[:position], header[:customer_account], header[:parties][0][:account_number]]
    end
  end

  def test_missing_values_are_nil_without_an_error
    catalog = only_catalog('BCT', 'N1', 'LIN', 'CTP', 'PO4', 'PID', 'REF')
    item = catalog.items[0]

    assert_equal [nil], catalog.header.except(:parties).values.uniq
    assert_equal [nil], item.except(:position, :codes, :prices, :packs, :descriptions, :references, :errors).values.uniq
    assert_equal [nil], item.values_at(:prices, :packs, :descriptions, :references).flatten.flat_map(&:values).uniq
    assert_predicate catalog, :success?
  end

  def test_unreadable_values_are_nil_with_an_error
    catalog = only_catalog(BCT, LINE, "PID*F****NA\xFFME", 'CTP**INV*1,5', 'N9*ZZ*MANY', 'DTM*036*SOON', 'CTT*Z')
    item = catalog.items[0]

    assert_equal ['NAME', nil, nil, nil], item.values_at(:name, :price, :quantity, :expiration_date)
    assert_equal(%w[CTP-price CTP-amount N9-quantity DTM-expiration_date CTT-line_count],
                 catalog.errors.map { |error| "#{error.segment_type}-#{error.field_name}" })
  end

  # A later line can still have a good name.
  def test_a_name_without_a_readable_part_is_nil_with_an_error
    item = parse_documents(EdiScanner::Catalog832.new, [BCT, LINE, "PID*F****\xFF \xFF", 'PID*F****NAME']).documents[0].items[0]

    assert_equal ['NAME', %i[name text]], [item[:name], item[:errors].map(&:field_name)]
    assert_equal([nil, 'NAME'], item[:descriptions].map { |description| description[:text] })
  end

  def test_wrong_line_count
    error = only_catalog(BCT, LINE, 'CTT*2').errors.first

    assert_equal [:line_count_mismatch, 2, 1], [error.error_type, error.expected, error.actual]
  end

  def test_file_that_is_cut_off
    result = parse_documents(EdiScanner::Catalog832.new, [BCT, BUYER, LINE, PRICE, LINE, PRICE], cut: 4)

    assert_equal([BigDecimal('10.5'), nil], result.documents[0].items.map { |item| item[:price] })
    assert_equal([:missing_segment], result.documents[0].errors.map(&:error_type))
    refute_predicate result, :success?
  end

  private

  def only_catalog(*body)
    parse_documents(EdiScanner::Catalog832.new, body).documents.first
  end
end
