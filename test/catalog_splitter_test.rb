# frozen_string_literal: true

require 'test_helper'
require 'tempfile'

class CatalogSplitterTest < Minitest::Test
  FIRST = ['ST*832*1', 'BCT*PC', 'N1*BY*FIRST*91*CUST1', 'LIN*1*VC*A1', 'CTP**INV*10', 'LIN*2*VC*A2', 'SE*7*1'].freeze
  SECOND = ['ST*832*2', 'BCT*PC', 'N1*BY*SECOND*91*CUST2', 'CTP**INV*99', 'LIN*1*VC*A1', 'CTP**INV*20', 'SE*7*2'].freeze
  CONFIG = {
    fields: { sku: { segment: 'LIN', after_qualifier: 'VC' }, price: { segment: 'CTP', index: 3, qualifier: { index: 2, value: 'INV' } } }
  }.freeze

  def self.header(receiver = 'RECEIVER')
    ["ISA*00*#{' ' * 10}*00*#{' ' * 10}*ZZ*#{'SENDER'.ljust(15)}*ZZ*#{receiver.ljust(15)}*270101*1200*U*00401*000000001*0*P*>",
     "GS*SC*SENDER*#{receiver}"]
  end
  HEADER = header.freeze

  # Some files end a segment with a newline only. Others have a newline after every "~".
  ['~', "\n", "~\n", "~\r\n"].each_with_index do |ending, number|
    define_method(:"test_gives_each_catalog_its_own_file_with_ending_#{number}") do
      with_file([HEADER, FIRST, SECOND, 'GE*2*1', 'IEA*1*1'], ending) do |path|
        assert_equal [HEADER + FIRST, HEADER + SECOND + ['GE*2*1', 'IEA*1*1']], contents(path, ending)
      end
    end

    define_method(:"test_gives_back_a_file_with_one_catalog_with_ending_#{number}") do
      with_file([HEADER, FIRST], ending) { |path| assert_equal [path], paths(path) }
    end
  end

  def test_reads_each_customers_own_items
    with_file([HEADER, FIRST, SECOND]) do |path|
      found = []
      EdiScanner.each_catalog(path) do |catalog|
        found << [EdiScanner.extract_metadata(catalog)[:external_customer_id],
                  EdiScanner.each(catalog, config: CONFIG, skip_duplicates: true).to_a]
      end

      # A2 has no price. Read from the whole file, it would take the 99 from the next catalog's header.
      assert_equal [['CUST1', [{ sku: 'A1', price: '10' }, { sku: 'A2' }]], ['CUST2', [{ sku: 'A1', price: '20' }]]], found
    end
  end

  def test_each_catalog_keeps_the_header_it_was_sent_in
    other = self.class.header('OTHER')
    second_group = 'GS*SC*SENDER*GROUP2'

    with_file([HEADER, FIRST, second_group, SECOND, other, FIRST]) do |path|
      assert_equal [HEADER + FIRST, [HEADER.first, second_group] + SECOND, other + FIRST], contents(path)
    end
  end

  def test_leaves_out_documents_that_are_not_catalogs
    with_file([HEADER, 'ST*997*1', 'AK1*SC*1', 'SE*3*1', FIRST, 'ST*997*2', 'AK1*SC*1', 'SE*3*2', SECOND]) do |path|
      assert_equal [HEADER + FIRST, HEADER + SECOND], contents(path)
    end
  end

  def test_gives_back_a_file_without_a_readable_header
    with_file([FIRST, SECOND]) { |path| assert_equal [path], paths(path) }
    with_file([]) { |path| assert_equal [path], paths(path) }
  end

  def test_uses_the_files_own_separators
    with_file([HEADER, FIRST, SECOND].flatten.map { |segment| segment.tr('*', '|') }, '^') do |path|
      assert_equal 2, paths(path).size
    end
  end

  def test_deletes_each_temporary_file
    with_file([HEADER, FIRST, SECOND]) do |path|
      assert_equal([false, false], paths(path).map { |catalog| File.exist?(catalog) })

      error = assert_raises(RuntimeError) { EdiScanner.each_catalog(path, &method(:raise)) }
      refute_path_exists error.message
    end
  end

  private

  def paths(path)
    found = []
    EdiScanner.each_catalog(path) { |catalog| found << catalog }
    found
  end

  def contents(path, ending = '~')
    found = []
    EdiScanner.each_catalog(path) { |catalog| found << File.read(catalog).split(ending[0]).map(&:strip).reject(&:empty?) }
    found
  end

  def with_file(segments, ending = '~')
    Tempfile.create('catalogs', binmode: true) do |file|
      file.write(segments.flatten.map { |segment| "#{segment}#{ending}" }.join)
      file.close
      yield file.path
    end
  end
end
