# frozen_string_literal: true

require 'test_helper'

# Lines that belong to the line above them, on more than one level. No type needs that yet, so this one is made up.
class LevelsTest < Minitest::Test
  include TestHelper

  class MadeUp999 < EdiScanner::Base::Parser
    DEFAULTS = {
      document_type: '999', item_segment: 'LIN', summary_segments: %w[CTT], codes_start: { 'LIN' => 2 },
      header: { number: { segment: 'BCT', index: 1 } },
      item: { sku: { segment: 'LIN', after_qualifier: 'VC' }, note: { segment: 'MSG', index: 1 } },
      price: { amount: { segment: 'CTP', index: 3, type: :decimal }, starts_on: { segment: 'DTM', index: 2 } },
      step: { quantity: { segment: 'QTY', index: 2, type: :integer }, note: { segment: 'MSG', index: 1 } },
      summary: {},
      lists: { item: { prices: :price }, price: { steps: :step } },
      levels: { price: { starts: 'CTP', holds: %w[DTM] }, step: { starts: 'QTY', holds: %w[MSG] } }
    }.freeze
  end

  def test_each_line_goes_to_the_level_it_belongs_to
    prices = items('LIN**VC*A', 'CTP***5', 'QTY*1*10', 'MSG*TEN', 'QTY*1*20', 'DTM*007*20270101', 'CTP***4', 'DTM*007*20270201')[0][:prices]

    assert_equal [{ amount: BigDecimal(5), starts_on: '20270101', steps: [{ quantity: 10, note: 'TEN' }, { quantity: 20, note: nil }] },
                  { amount: BigDecimal(4), starts_on: '20270201', steps: [] }], prices
  end

  def test_a_line_that_no_open_level_holds_ends_them_all
    item = items('LIN**VC*A', 'CTP***5', 'QTY*1*10', 'PID*F', 'MSG*ITEM', 'DTM*007*20270101', 'QTY*1*20')[0]

    assert_equal 'ITEM', item[:note]
    assert_equal [{ amount: BigDecimal(5), starts_on: nil, steps: [{ quantity: 10, note: nil }] }], item[:prices]
  end

  def test_a_new_item_ends_the_levels_of_the_last_one
    assert_equal([1, 0], items('LIN**VC*A', 'CTP***5', 'LIN**VC*B', 'DTM*007*20270101', 'QTY*1*10').map { |item| item[:prices].size })
  end

  def test_the_summary_ends_the_levels
    assert_equal [{ amount: BigDecimal(5), starts_on: nil, steps: [] }],
                 items('LIN**VC*A', 'CTP***5', 'CTT*1', 'DTM*007*20270101', 'QTY*1*10')[0][:prices]
  end

  private

  def items(*body)
    parse_documents(MadeUp999.new, body).documents[0].items
  end
end
