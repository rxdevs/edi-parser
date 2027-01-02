# frozen_string_literal: true

require 'test_helper'

# The checks every type shares, such as control numbers, are in invoice_810_test.rb.
class Acknowledgement855Test < Minitest::Test
  include TestHelper

  BAK = 'BAK*06*AD*PO001*20270101'
  LINE = 'PO1*10*2*EA*10.50**N4*00000000001*VN*SKU1'
  ACCEPTED = 'ACK*IA*2*EA****VN*SKU1'

  def test_reads_an_acknowledgement
    order = only_order(BAK, 'REF*ZZ*OTHER', 'REF*VR*V100', LINE, 'ACK*IQ*1*EA****VN*SKU1*N4*00000000001', 'CTT*1')

    assert_equal({ order_number: 'PO001', vendor_order_number: 'V100' }, order.header)
    assert_equal [{ position: 1, line_number: '10', sku: 'SKU1', ndc: '00000000001', quantity: 2, unit: 'EA',
                    price: BigDecimal('10.50'), codes: [%w[N4 00000000001], %w[VN SKU1]],
                    answers: [{ status: 'IQ', quantity: 1, sku: 'SKU1', ndc: '00000000001',
                                codes: [%w[VN SKU1], %w[N4 00000000001]] }], errors: [] }], order.items
    assert_equal({ line_count: 1 }, order.summary)
    assert_predicate order, :success?
  end

  def test_each_line_keeps_its_own_answers
    items = only_order(BAK, LINE, 'ACK*IA*1*EA****VN*SKU1', 'ACK*IB*1*EA****VN*SKU1', LINE, LINE, 'ACK*IR*0*EA', 'CTT*3').items

    assert_equal([[['IA', 1], ['IB', 1]], [], [['IR', 0]]],
                 items.map { |item| item[:answers].map { |answer| answer.values_at(:status, :quantity) } })
  end

  def test_substitute_does_not_replace_what_was_ordered
    item = only_order(BAK, LINE, 'ACK*IS*2*EA****VN*SKU2*ND*00000000002').items[0]

    assert_equal %w[SKU1 00000000001], item.values_at(:sku, :ndc)
    assert_equal %w[SKU2 00000000002], item[:answers][0].values_at(:sku, :ndc)
  end

  # Some vendors print an NDC after VC, and their own item number only in the answer.
  def test_item_number_that_only_the_answer_has
    body = [BAK, 'PO1*1*2*EA*10.50**VC*00000000001', 'ACK*IA*2*EA*067*20270102**VN*SKU1*VC*00000000001']
    parser = EdiScanner::Acknowledgement855.new(item: { sku: { segment: 'ACK', after_qualifier: 'VN' } })
    item = only_order(*body).items[0]

    assert_nil item[:sku]
    assert_equal [%w[VC 00000000001]], item[:codes]
    assert_equal [%w[VN SKU1], %w[VC 00000000001]], item[:answers][0][:codes]
    assert_equal 'SKU1', parse_documents(parser, body).documents[0].items[0][:sku]
  end

  def test_two_orders_in_one_file
    result = parse([BAK, LINE, ACCEPTED], ['BAK*06*AD*PO002*20270101', LINE, LINE])

    assert_equal([['PO001', 1], ['PO002', 2]], result.documents.map { |order| [order.header[:order_number], order.items.size] })
    assert_predicate result, :success?
  end

  def test_missing_values_are_nil_without_an_error
    order = only_order('BAK*06*AD', 'PO1', 'ACK')

    assert_equal [nil, nil], order.header.values
    assert_equal [nil], order.items[0].except(:position, :codes, :answers, :errors).values.uniq
    assert_equal [nil], order.items[0][:answers][0].except(:codes).values.uniq
    assert_predicate order, :success?
  end

  def test_unreadable_values_are_nil_with_an_error
    order = only_order(BAK, 'PO1*10*X*EA*1,5', "ACK*IA*Y*EA****VN*12\xFF34", 'CTT*Z')

    assert_equal [nil, nil], order.items[0].values_at(:quantity, :price)
    assert_equal [nil, nil], order.items[0][:answers][0].values_at(:quantity, :sku)
    assert_equal(%w[PO1-quantity PO1-price ACK-quantity ACK-sku ACK-codes CTT-line_count],
                 order.errors.map { |error| "#{error.segment_type}-#{error.field_name}" })
  end

  def test_wrong_line_count
    error = only_order(BAK, LINE, ACCEPTED, 'CTT*2').errors.first

    assert_equal [:line_count_mismatch, 2, 1], [error.error_type, error.expected, error.actual]
  end

  def test_file_that_is_cut_off
    result = parse([BAK, LINE, ACCEPTED, LINE, ACCEPTED], cut: 4)

    assert_equal([1, 0], result.documents[0].items.map { |item| item[:answers].size })
    assert_equal([:missing_segment], result.documents[0].errors.map(&:error_type))
    refute_predicate result, :success?
  end

  private

  def parse(*bodies, **)
    parse_documents(EdiScanner::Acknowledgement855.new, *bodies, **)
  end

  def only_order(*body)
    result = parse(body)
    assert_empty result.errors
    result.documents.fetch(0)
  end
end
