# frozen_string_literal: true

require 'test_helper'
require 'tempfile'

class Catalog832Test < Minitest::Test
  ISA = "ISA*00*#{' ' * 10}*00*#{' ' * 10}*ZZ*#{'SENDER'.ljust(15)}*ZZ*#{'RECEIVER'.ljust(15)}*270101*1200*U*00401*000000001*0*P*>".freeze
  # No SE, GE or IEA. Real catalogs can end like this, and it is not an error for an 832.
  CATALOG = [
    ISA, 'GS*SC*SENDER*RECEIVER*20270101*1200*1*X*004010', 'ST*832*0001', 'BCT*PC*1', 'N1*BY*SHOP*91*BUYER1', 'REF*11*ACCOUNT1',
    'LIN*1*VC*A1*N4*00000000001', 'PID*F****First', 'PID*F****Second', 'CTP**AWP*12', 'CTP**INV*10.50', 'CTP**INV*11',
    'LIN*2*VC*A1*N4*00000000001', 'CTP**INV*99',
    'LIN*3*VC*B2', 'PID*F****Third', 'CTP**INV*3'
  ].freeze
  CONFIG = {
    fields: {
      sku: { segment: 'LIN', after_qualifier: 'VC', required: true },
      ndc: { segment: 'LIN', after_qualifier: 'N4', required: true },
      names: { segment: 'PID', index: 5, collect: true, transform: ->(text) { text.upcase } },
      price: { segment: 'CTP', index: 3, qualifier: { index: 2, value: 'INV' }, transform: ->(text) { BigDecimal(text) } }
    }
  }.freeze

  def test_gives_the_same_items_and_errors_as_each
    with_catalog do |path|
      [{}, { skip_duplicates: true }, { encoding: 'UTF-8' }, { enhance_items: true }].each do |options|
        expected = EdiScanner.each(path, config: CONFIG, **options).to_a

        assert_equal plain(expected), plain(items(path, **options)), options
      end
    end
  end

  def test_reads_the_values
    with_catalog do |path|
      first, second = items(path, skip_duplicates: true)

      assert_equal({ sku: 'A1', ndc: '00000000001', price: BigDecimal('10.5'), names: %w[FIRST SECOND] }, first)
      assert_equal ['B2', BigDecimal(3), [:ndc]], [second[:sku], second[:price], second[:_errors].map(&:field_name)]
    end
  end

  def test_gives_the_same_metadata_as_extract_metadata
    party = nil
    last_party = lambda do |id, elements, _raw|
      party = elements[1] if id == 'N1'
      elements[2] if id == 'REF' && party == 'BY'
    end
    rules = { buyer: { segment: 'N1', index: 4, qualifier: { index: 1, value: 'BY' } }, account: last_party }

    with_catalog do |path|
      metadata = EdiScanner::Catalog832.new(config: CONFIG).extract_metadata(path, rules)

      assert_equal EdiScanner.extract_metadata(path, rules), metadata
      assert_equal [true, 'PC', 'BUYER1', 'ACCOUNT1'], metadata.values_at(:is_832, :catalog_type, :buyer, :account)
    end
  end

  # Without an ISA the separators can't be detected, so both calls need the ones in the config.
  def test_uses_the_separators_and_item_segment_for_items_and_metadata
    content = "ST|832|1\nBCT|PC\nIT8|VC|A1\nBCT|XX\n"
    fields = { sku: { segment: 'IT8', after_qualifier: 'VC' } }

    with_catalog(content) do |path|
      [{ segment_separator: "\n", element_separator: '|', item_segment: 'IT8', fields: fields },
       { 'segment_separator' => "\n", 'element_separator' => '|', 'item_segment' => 'IT8', 'fields' => fields }].each do |config|
        catalog = EdiScanner::Catalog832.new(config: config)

        assert_equal [{ sku: 'A1' }], catalog.each_item(path).to_a
        assert_equal 'PC', catalog.extract_metadata(path)[:catalog_type]
      end
    end
  end

  def test_an_option_wins_over_the_config_and_a_blank_one_does_not
    with_catalog("ST|832|1\nBCT|PC\n") do |path|
      config = { segment_separator: "\n", element_separator: '*', fields: {} }

      assert_equal 'PC', EdiScanner::Catalog832.new(config: config, element_separator: '|').extract_metadata(path)[:catalog_type]
      assert_equal 'PC', EdiScanner::Catalog832.new(config: { **config, element_separator: '|' }, element_separator: nil)
                                               .extract_metadata(path)[:catalog_type]
    end
  end

  def test_one_catalog_reads_several_files
    catalog = EdiScanner::Catalog832.new(config: CONFIG, skip_duplicates: true)

    with_catalog do |path|
      assert_equal(%w[A1 B2], catalog.each_item(path).map { |item| item[:sku] })
      assert_equal(%w[A1 B2], catalog.each_item(path).map { |item| item[:sku] })
    end
  end

  def test_reads_one_item_at_a_time
    read = []
    fields = { sku: { segment: 'LIN', after_qualifier: 'VC', transform: ->(sku) { read.push(sku).last } } }

    with_catalog do |path|
      assert_equal({ sku: 'A1' }, EdiScanner::Catalog832.new(config: { fields: fields }).each_item(path).first)
      assert_equal %w[A1], read
    end
  end

  private

  def with_catalog(content = CATALOG.map { |segment| "#{segment}~" }.join)
    Tempfile.create('catalog') do |file|
      file.write(content)
      file.close
      yield file.path
    end
  end

  def items(path, **options)
    found = []
    EdiScanner::Catalog832.new(config: CONFIG, **options).each_item(path) { |item| found << item }
    found
  end

  # Errors are compared by their content.
  def plain(items)
    items.map { |item| item.merge(_errors: item[:_errors]&.map(&:to_h)) }
  end
end
