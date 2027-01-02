# frozen_string_literal: true

require 'test_helper'

# Every type follows docs/design.md. A new one is checked here without a change to this file.
class ParserContractTest < Minitest::Test
  include TestHelper

  BASE = EdiScanner::Base::Parser
  OVERRIDES = EdiScanner::Base::Overrides
  TYPES = [nil, :text, :decimal, :cents, :integer, :date].freeze

  TestHelper.types.each do |parser|
    defaults = parser::DEFAULTS
    sections = defaults.except(*OVERRIDES::SETTINGS)
    number = defaults[:document_type]

    define_method("test_#{number}_is_named_after_its_type") do
      file = parser.name.split('::').last.gsub(/([a-z])([A-Z0-9])/, '\1_\2').downcase

      assert parser.name.end_with?(number)
      assert_path_exists File.expand_path("../lib/edi_scanner/#{file}.rb", __dir__)
    end

    define_method("test_#{number}_replaces_only_build_document") do
      replaced = parser.private_instance_methods(false) & BASE.private_instance_methods

      assert_empty parser.public_instance_methods(false)
      assert_empty replaced - [:build_document]
      assert_empty parser.subclasses, 'a type never inherits from another type'
    end

    define_method("test_#{number}_rules_are_plain_data") do
      assert Ractor.shareable?(defaults), 'an application could change the defaults of every later parser'
      assert Marshal.dump(defaults), 'a lambda would raise here'
      sections.each_value.flat_map(&:to_a).each do |name, rule|
        assert_nil OVERRIDES.problem_with(rule, rule[:type]), name
        assert_includes TYPES, rule[:type], name
        refute rule.key?(:required), 'only an application knows what it needs'
      end
      sections.each { |section, rules| rules.each { |name, rule| assert_nil OVERRIDES.place_problem(section, rule, defaults), name } }
    end

    # One document can be a whole catalog, so neither a line nor a finished item may stay in memory.
    define_method("test_#{number}_forgets_each_line") do
      with_documents(number, [['HL*1**I', "#{defaults[:item_segment]}*1*1"] * 1000]) do |path|
        parser.new.each_document(path) { assert_operator in_memory(EdiScanner::Base::Segment), :<, 50 }
        count = 0
        parser.new.each_item(path) do
          next unless ((count += 1) % 500).zero?

          assert_operator in_memory(EdiScanner::Base::Segment), :<, 50
          assert_operator in_memory(Hash) { |hash| hash.key?(:position) && hash[:position] > 100 }, :<, 50
        end
        assert_equal 1000, count

        parser.new.each_document(path, stream: true) do |document|
          document.items.each_slice(500) { assert_operator in_memory(EdiScanner::Base::Segment), :<, 50 }
        end
      end
    end

    define_method("test_#{number}_header_field_can_be_in_the_isa") do
      field = sections[:header].find { |_name, rule| rule[:type].nil? }.first
      result = parse_documents(parser.new(header: { field => { segment: 'ISA', index: 6 } }), [], [])

      assert_equal(%w[SENDER SENDER], result.documents.map { |document| document.header[field] })
    end

    define_method("test_#{number}_takes_a_proc_for_a_value") do
      rule = { segment: defaults[:item_segment], index: 1, transform: ->(text) { "SKU-#{text}" } }
      with_documents(number, [['HL*1**I', "#{defaults[:item_segment]}*7*1"]]) do |path|
        assert_equal(['SKU-7'], parser.new(item: { sku: rule }).to_enum(:each_item, path).map { |item, *| item[:sku] })
      end
    end

    define_method("test_#{number}_reports_a_missing_required_value") do
      rule = { segment: defaults[:item_segment], after_qualifier: 'VN', required: true }
      with_documents(number, [['HL*1**I', "#{defaults[:item_segment]}*1*1*EA*1**VN*A", 'HL*2**I', "#{defaults[:item_segment]}*2*1*EA*1**XX*B"]]) do |path|
        errors = parser.new(item: { sku: rule }).parse(path).documents[0].items.map { |item| item[:errors].select { |error| error.field_name == :sku } }

        assert_equal [0, 1], errors.map(&:size)
        assert_includes [6, 7], errors[1][0].line_number, 'the first line of the item'
      end
    end

    # While streaming, the problems at the end come too late to do something with the item.
    define_method("test_#{number}_item_has_the_problems_in_its_own_lines") do
      start = defaults[:item_segment]
      rules = { header: { sections[:header].keys.first => { segment: 'ZZ1', index: 1 } }, item: { quantity: { segment: start, index: 1 } } }
      rules[:summary] = { sections[:summary].keys.last => { segment: defaults[:summary_segments].last, index: 1 } }
      body = ["ZZ1*\xFF", 'HL*1**I', "#{start}*X*1", 'HL*2**I', "#{start}*5*1", 'HL*3**I', "#{start}*Y*1", "#{defaults[:summary_segments].last}*\xFF"]
      with_documents(number, [body]) do |path|
        found = []
        at_the_end = parser.new(**rules).each_item(path) { |item, *| found << item[:errors].filter_map(&:field_name) }

        assert_equal [[:quantity], [], [:quantity]], found
        assert_equal [rules[:header].keys[0], :quantity, :quantity, rules[:summary].keys[0]], at_the_end.map(&:field_name).compact
      end
    end

    # The damaged line can be the start of the next item. Then the lines after it aren't those of this one.
    define_method("test_#{number}_gives_an_item_no_lines_after_a_damaged_one") do
      parser_with_quantity = parser.new(item: { quantity: { segment: 'ZZ1', index: 1 } })
      start = defaults[:item_segment]
      body = ['HL*1**I', "#{start}*1*1", "H\xFFL*2**I", "#{start[0, 2]}\xFF*2*1", 'ZZ1*5', 'HL*3**I', "#{start}*3*1", 'ZZ1*6']
      items = parse_documents(parser_with_quantity, body).documents[0].items

      assert_equal([nil, 6], items.map { |item| item[:quantity] })
      assert_equal [6], items[0][:errors].select { |error| error.error_type == :unread_segment }.map(&:line_number).first(1)
      assert_empty(items[1][:errors].select { |error| error.error_type == :unread_segment })
    end

    # The damaged line can be the start of the first item. Then the lines after it aren't those of the header.
    define_method("test_#{number}_gives_the_header_no_lines_after_a_damaged_one") do
      field = sections[:header].keys.first
      with_field = parser.new(header: { field => { segment: 'ZZ1', index: 1 } })
      item = ['HL*1**I', "#{defaults[:item_segment]}*1*1"]
      headers = parse_documents(with_field, ['ZZ1*A', "\xFFHL*1", 'ZZ1*B', item], ["\xFFHL*1", 'ZZ1*B', item]).documents

      assert_equal(['A', nil], headers.map { |document| document.header[field] })
      assert_equal([[:unread_segment, 1]] * 2, headers.map { |document| [document.errors[0].error_type, document.items.size] })
    end

    # When the lines between two documents are lost, the items of the second one must not go to the first.
    define_method("test_#{number}_ends_a_document_where_the_next_one_starts") do
      first = defaults[:first_segment]
      body = [first, 'HL*1**I', "#{defaults[:item_segment]}*1*1"]
      with_documents(number, [body + body, body]) do |path|
        result = parser.new.parse(path)
        streamed = []
        parser.new.each_document(path, stream: true) { |document| streamed << document.items.count }

        assert_includes sections[:header].values.map { |rule| rule[:segment] }, first
        assert_equal [[1, 1], [1, 1]], [result.documents.map { |document| document.items.size }, streamed]
        assert_equal [:unread_segment, 7], [result.errors[0].error_type, result.errors[0].line_number]
        assert_includes result.documents[0].errors.map(&:error_type), :missing_segment
      end
    end

    define_method("test_#{number}_documents_share_no_text") do
      field = sections[:header].find { |_name, rule| rule[:type].nil? }.first
      with_documents(number, [[], []]) do |path|
        documents = parser.new(header: { field => { segment: 'ISA', index: 6 } }).to_enum(:each_document, path)

        assert_equal(%w[SENDER-X SENDER-X], documents.map { |document| document.header[field] << '-X' })
      end
    end

    define_method("test_#{number}_streams_the_same_document") do
      body = ['HL*1**O', 'HL*2*1*I', "#{defaults[:item_segment]}*1*1", 'HL*3*1*I', "#{defaults[:item_segment]}*X*1"]
      with_documents(number, [body, [], body]) do |path|
        whole = parser.new.parse(path).documents
        streamed = []
        parser.new.each_document(path, stream: true) do |document|
          items = document.items.map { |item, *| item.except(:errors) }
          streamed << [document.position, document.control_number, document.header, items, document.summary, document.errors.map(&:to_h)]
        end

        assert_equal(whole.map { |d| [d.position, d.control_number, d.header, d.items.map { |i| i.except(:errors) }, d.summary, d.errors.map(&:to_h)] },
                     streamed)
      end
    end

    define_method("test_#{number}_lists_name_real_sections") do
      assert_empty defaults[:lists].flat_map { |part, lists| [part, *lists.values] } - sections.keys
      assert_empty defaults.fetch(:levels, {}).keys - defaults[:lists].each_value.flat_map(&:values)
      sections.each_key { |section| OVERRIDES.check_one_segment(section, defaults) }
    end

    define_method("test_#{number}_says_where_the_codes_start") do
      rules = sections.each_value.flat_map(&:values).select { |rule| rule.key?(:after_qualifier) }

      assert_empty [defaults[:item_segment], *rules.map { |rule| rule[:segment] }].compact - defaults[:codes_start].keys
    end
  end

  private

  def in_memory(type, &)
    GC.start
    ObjectSpace.each_object(type).count(&)
  end
end
