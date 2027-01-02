# frozen_string_literal: true

require 'test_helper'
require 'tempfile'

class OverridesTest < Minitest::Test
  include TestHelper

  DEFAULTS = EdiScanner::Invoice810::DEFAULTS
  SEGMENTS = [
    "ISA*00*#{' ' * 10}*00*#{' ' * 10}*ZZ*#{'SENDER'.ljust(15)}*ZZ*#{'RECEIVER'.ljust(15)}*270101*1200*U*00401*000000001*0*P*>",
    'GS*IN*SENDER*RECEIVER*20270101*1200*77*X*004010', 'ST*810*0001',
    'BIG*20270101*INV1**PO1', 'REF*IT*DEFAULT', 'REF*ZZ*OTHER', 'N1*BY*BUYER*92*BUYER2', 'N1*ST*SHOP*92*SHOP92', 'N1*ST*SHOP*91*SHOP91',
    'IT1*7*2*EA*10.50**VC*CATALOG*VN*VENDOR*N4*00000000001', 'LIN**SK*FROMLIN*VN*LINVENDOR', 'SAC*C*D240***150', 'SLN*1*HANDLING*275',
    'TDS*2250*3', 'CTT*1', 'SE*14*0001', 'GE*1*77', 'IEA*1*000000001'
  ].freeze

  def test_sending_nothing_uses_the_defaults
    assert_equal ['DEFAULT', 'VENDOR', BigDecimal('22.5')], values(invoice)
  end

  def test_one_field_is_replaced_and_the_others_stay
    changed = invoice(header: { customer_account: { segment: 'REF', index: 2, qualifier: { index: 1, value: 'ZZ' } } })

    assert_equal 'OTHER', changed.header[:customer_account]
    assert_equal invoice.header.except(:customer_account), changed.header.except(:customer_account)
    assert_equal [invoice.items, invoice.summary], [changed.items, changed.summary]
  end

  # The default rule has a qualifier. This one doesn't, so the first N1 wins.
  def test_the_whole_rule_is_replaced
    assert_equal 'BUYER2', account(segment: 'N1', index: 4)
  end

  def test_every_field_can_be_sent
    assert_equal invoice, invoice(**DEFAULTS.except(*EdiScanner::Base::Overrides::SETTINGS))
  end

  def test_fields_in_several_sections
    changed = invoice(header: { invoice_number: { segment: 'BIG', index: 4 } },
                      item: { sku: { segment: 'IT1', after_qualifier: 'N4' } },
                      summary: { total: { segment: 'TDS', index: 2 } })

    assert_equal ['PO1', '00000000001', BigDecimal('0.03')],
                 [changed.header[:invoice_number], changed.items[0][:sku], changed.summary[:total]]
  end

  def test_a_list_of_codes_is_in_priority_order
    assert_equal 'CATALOG', sku(after_qualifier: %w[VC VN])
    assert_equal 'VENDOR', sku(after_qualifier: %w[XX VN VC])
  end

  def test_all_conditions_must_match
    both = [{ index: 1, value: 'ST' }, { index: 3, value: '91' }]

    assert_equal 'SHOP91', account(segment: 'N1', index: 4, qualifier: both)
    assert_nil account(segment: 'N1', index: 4, qualifier: [both[0], { index: 3, value: '11' }])
  end

  def test_a_condition_can_allow_several_values
    assert_equal 'BUYER2', account(segment: 'N1', index: 4, qualifier: { index: 1, value: %w[ST BY] })
  end

  def test_codes_in_a_segment_the_type_does_not_list
    assert_equal 'FROMLIN', sku(segment: 'LIN', after_qualifier: 'SK')
    assert_equal 'LINVENDOR', sku(segment: 'LIN', after_qualifier: %w[XX VN])
    assert_nil sku(segment: 'LIN', after_qualifier: 'XX')
  end

  def test_the_type_stays
    price = invoice(item: { price: { segment: 'IT1', index: 2 } }).items[0][:price]

    assert_instance_of BigDecimal, price
    assert_equal :invalid_format, invoice(item: { price: { segment: 'IT1', index: 3 } }).errors[0].error_type
  end

  def test_a_whole_charge_can_move_to_another_segment
    charge = { type: 1, code: 2, amount: 3, description: 2 }.transform_values { |index| { segment: 'SLN', index: index } }

    assert_equal [{ type: '1', code: 'HANDLING', amount: BigDecimal('2.75'), description: 'HANDLING' }],
                 invoice(charge: charge).items[0][:charges]
  end

  # The proc gets the text from the file, so it can read a form that the field's own type can't.
  def test_a_proc_makes_the_value_from_the_text
    changed = invoice(header: { invoice_date: { segment: 'BIG', index: 1, transform: ->(text) { Date.strptime(text, '%Y%d%m') } } },
                      item: { price: { segment: 'IT1', index: 4, transform: ->(text) { "$#{text}" } } },
                      charge: { amount: { segment: 'SAC', index: 5, transform: :to_i.to_proc } })

    assert_equal [Date.new(2027, 1, 1), '$10.50', 150],
                 [changed.header[:invoice_date], changed.items[0][:price], changed.items[0][:charges][0][:amount]]
    assert_predicate changed, :success?
  end

  def test_a_proc_that_gives_nil_leaves_the_field_to_a_later_line
    skip_first = ->(text) { text unless text.end_with?('92') }

    assert_equal 'SHOP91', account(segment: 'N1', index: 4, qualifier: { index: 1, value: 'ST' }, transform: skip_first)
    assert_nil sku(after_qualifier: 'VN', transform: ->(_text) {})
    assert_predicate invoice(item: { sku: { segment: 'IT1', index: 7, transform: ->(_text) {} } }), :success?
  end

  # Date, BigDecimal and Integer raise an ArgumentError for a text that they can't read.
  def test_a_proc_that_can_not_read_the_text_is_a_problem_in_the_file
    changed = invoice(item: { price: { segment: 'IT1', index: 3, transform: ->(text) { BigDecimal(text) } } })

    assert_nil changed.items[0][:price]
    assert_equal([%i[invalid_format price]], changed.errors.map { |error| [error.error_type, error.field_name] })
  end

  def test_a_proc_can_not_change_the_codes
    item = invoice(item: { sku: { segment: 'IT1', after_qualifier: 'VN', transform: ->(text) { text << '-X' } } }).items[0]

    assert_equal %w[VENDOR-X VENDOR], [item[:sku], item[:codes].to_h['VN']]
  end

  def test_a_mistake_in_a_proc_is_raised
    assert_raises(NoMethodError) { invoice(item: { sku: { segment: 'IT1', index: 7, transform: ->(text) { text.no_such_method } } }) }
  end

  def test_a_proc_never_gets_a_damaged_value
    read = []
    keep = ->(text) { read.push(text).last }
    rules = { sku: { segment: 'IT1', index: 7, transform: keep }, name: { segment: 'PID', index: 5, transform: keep } }
    with_documents('810', [["IT1*1*2*EA*1**VN*12\xFF34", "PID*F****NA\xFFME"]]) { |path| EdiScanner::Invoice810.new(item: rules).parse(path) }

    assert_equal ['NAME'], read
  end

  def test_a_required_value_that_is_missing_is_an_error_of_the_item
    rules = { sku: { segment: 'IT1', after_qualifier: 'VN', required: true }, name: { segment: 'PID', index: 5, required: true } }
    lines = ['BIG*20270101*INV1', 'IT1*1*2*EA*1**VN*A', 'PID*F****ONE', 'IT1*2*2*EA*1**N4*00000000001', 'PID*F****TWO', 'IT1*3*2*EA*1', 'TDS*600']
    document = parse_documents(EdiScanner::Invoice810.new(item: rules), lines).documents[0]

    assert_equal([[], [[:sku, 'IT1', 7]], [[:sku, 'IT1', 9], [:name, 'PID', 9]]],
                 document.items.map { |item| item[:errors].map { |error| [error.field_name, error.segment_type, error.line_number] } })
    assert_equal [%i[missing_value], 3, "Can't find sku in IT1"],
                 [document.errors.map(&:error_type).uniq, document.errors.size, document.errors[0].message]
  end

  # One problem is one error. A value that the proc turned into nil is missing for the application.
  def test_an_unreadable_required_value_has_one_error
    unreadable = invoice(item: { price: { segment: 'IT1', index: 3, required: true } })
    turned_to_nil = invoice(item: { sku: { segment: 'IT1', index: 7, required: true, transform: ->(_text) {} } })

    assert_equal([%i[invalid_format], %i[missing_value]], [unreadable, turned_to_nil].map { |document| document.errors.map(&:error_type) })
  end

  # The answer has a quantity of its own. Its problem must not hide that the line has none.
  def test_a_problem_in_a_part_of_the_item_does_not_hide_a_missing_value
    parser = EdiScanner::Acknowledgement855.new(item: { quantity: { segment: 'PO1', index: 2, required: true } })
    errors = parse_documents(parser, ['BAK*06*AD*PO1', 'PO1*1**EA', 'ACK*IA*X*EA']).documents[0].items[0][:errors]

    assert_equal([%w[ACK invalid_format], %w[PO1 missing_value]], errors.map { |error| [error.segment_type, error.error_type.to_s] })
  end

  def test_only_an_item_field_can_be_required
    assert_refused "header :order_number can't be required, only an item field can",
                   header: { order_number: { segment: 'BIG', index: 4, required: true } }
    assert_refused "charge :code can't be required, only an item field can", charge: { code: { segment: 'SAC', index: 2, required: true } }
    assert_refused 'item :sku needs true or false as required', item: { sku: { segment: 'IT1', index: 7, required: 'yes' } }
    assert_predicate invoice(item: { sku: { segment: 'IT1', index: 30, required: false } }), :success?
  end

  def test_the_line_count_can_come_from_another_segment
    error = invoice(summary: { line_count: { segment: 'TDS', index: 2 } }).errors[0]

    assert_equal [:line_count_mismatch, 'TDS', 3, 1], [error.error_type, error.segment_type, error.expected, error.actual]
  end

  # A message never has text from the file, and only a number can be compared.
  def test_a_count_that_a_proc_made_into_text_is_not_compared
    parser = EdiScanner::Invoice810.new(summary: { line_count: { segment: 'CTT', index: 1, transform: ->(text) { text } } })
    invoice = parse_documents(parser, ['IT1*1*1*EA*5', 'CTT*PRIVATE']).documents[0]

    assert_equal ['PRIVATE', []], [invoice.summary[:line_count], invoice.errors]
  end

  def test_an_override_never_changes_the_next_parser
    before = Marshal.dump(DEFAULTS)
    invoice(header: { customer_account: { segment: 'REF', index: 1 } }, item: { sku: { segment: 'IT1', index: 1 } })

    assert_equal before, Marshal.dump(DEFAULTS)
    assert_equal ['DEFAULT', 'VENDOR', BigDecimal('22.5')], values(invoice)
  end

  def test_refuses_unknown_names
    assert_refused 'Unknown section :footer', footer: {}
    assert_refused 'Unknown section :item_segment', item_segment: 'LIN'
    assert_refused 'Unknown section :levels', levels: {}
    assert_refused 'Unknown section "header"', 'header' => {}
    assert_refused 'header :po_date is not a field of this type', header: { po_date: { segment: 'BIG', index: 3 } }
    assert_refused 'header needs a hash of fields', header: nil
  end

  def test_refuses_a_rule_that_can_not_work
    {
      nil => 'needs a hash',
      { segment: 'IT1', indx: 7 } => 'has an unknown option: :indx',
      { segment: 'IT1', index: 7, type: :decimal } => "can't change its type",
      { index: 7 } => 'needs a segment in the document, such as REF',
      { segment: 'IT1*', index: 7 } => 'needs a segment in the document, such as REF',
      { segment: 'SE', index: 1 } => 'needs a segment in the document, such as REF',
      { segment: 'GS', index: 3 } => "can't be in GS, only a header field can",
      { segment: 'ST', index: 2 } => "can't be in ST, only a header field can",
      { segment: 'TDS', index: 1 } => "can't be in TDS, only a summary field can",
      { segment: :IT1, index: 7 } => 'needs a segment in the document, such as REF',
      { segment: 'IT1' } => 'needs index or after_qualifier, not both',
      { segment: 'IT1', index: 7, after_qualifier: 'VN' } => 'needs index or after_qualifier, not both',
      { segment: 'IT1', index: '7' } => 'needs an index from 1',
      { segment: 'IT1', index: 0 } => 'needs an index from 1',
      { segment: 'IT1', index: 7, transform: :upcase } => 'needs a proc as its transform',
      { segment: 'IT1', index: 7, transform: nil } => 'needs a proc as its transform',
      { segment: 'IT1', index: 7, transform: ->(text, _line) { text } } => 'needs a transform that takes one value',
      { segment: 'IT1', index: 7, transform: -> { 'A' } } => 'needs a transform that takes one value',
      { segment: 'IT1', after_qualifier: nil } => 'has a blank after_qualifier',
      { segment: 'IT1', after_qualifier: ['VN', ''] } => 'has a blank after_qualifier',
      { segment: 'IT1', after_qualifier: [] } => 'has a blank after_qualifier'
    }.each { |rule, problem| assert_refused "item :sku #{problem}", item: { sku: rule } }
  end

  # The first line starts the items, and the total ends them. So these would be nil in every file.
  def test_refuses_a_segment_that_is_read_in_another_part
    assert_refused "header :order_number can't be in IT1, only an item field can", header: { order_number: { segment: 'IT1', index: 1 } }
    assert_refused "header :order_number can't be in TDS, only a summary field can", header: { order_number: { segment: 'TDS', index: 1 } }
    assert_refused "summary :total can't be in IT1, only an item field can", summary: { total: { segment: 'IT1', index: 4 } }
    assert_refused "summary :total can't be in ST, only a header field can", summary: { total: { segment: 'ST', index: 2 } }
  end

  # An invoice has charges too, but only an ordered line has answers.
  def test_a_part_can_be_in_the_segments_of_what_it_belongs_to
    charge = ->(segment) { DEFAULTS[:charge].transform_values { { segment: segment, index: 2 } } }

    assert_equal [1, 1], [invoice(charge: charge['IT1']).items[0][:charges].size, invoice(charge: charge['TDS']).summary[:charges].size]
    error = assert_raises(EdiScanner::ConfigurationError) do
      EdiScanner::Acknowledgement855.new(answer: { status: { segment: 'CTT', index: 1 } })
    end
    assert_equal "answer :status can't be in CTT, only a summary field can", error.message
  end

  def test_takes_every_proc_that_can_take_one_value
    [:strip.to_proc, method(:String), proc { |text, _line| text }, ->(text, _line = nil) { text }, ->(*texts) { texts[0] }].each do |transform|
      assert_equal 'VENDOR', sku(after_qualifier: 'VN', transform: transform)
    end
  end

  def test_refuses_a_condition_that_can_not_work
    [nil, [], 'ST', { index: 1 }, { index: 1, value: nil }, { index: '1', value: 'ST' }, { index: 1, value: 'ST', x: 1 },
     { index: 1, 'value' => 'ST' }].each do |qualifier|
      assert_refused 'item :sku needs an index and a value in each qualifier',
                     item: { sku: { segment: 'IT1', index: 7, qualifier: qualifier } }
    end
  end

  def test_refuses_a_charge_read_from_two_segments
    assert_refused 'All charge fields must come from one segment, not SAC and REF',
                   charge: { description: { segment: 'REF', index: 2 } }
  end

  private

  def invoice(**)
    Tempfile.create('invoice') do |file|
      file.write(SEGMENTS.join('~'), '~')
      file.close
      result = EdiScanner::Invoice810.new(**).parse(file.path)
      assert_empty result.errors
      result.documents.fetch(0)
    end
  end

  def values(invoice)
    [invoice.header[:customer_account], invoice.items[0][:sku], invoice.summary[:total]]
  end

  def sku(segment: 'IT1', **rule)
    invoice(item: { sku: { segment: segment, **rule } }).items[0][:sku]
  end

  def account(**rule)
    invoice(header: { customer_account: rule }).header[:customer_account]
  end

  def assert_refused(message, **overrides)
    error = assert_raises(EdiScanner::ConfigurationError) { EdiScanner::Invoice810.new(**overrides) }

    assert_equal message, error.message
  end
end
