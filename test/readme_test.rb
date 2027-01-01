# frozen_string_literal: true

require 'test_helper'

# Runs the guide's examples on the made-up files in test/fixtures, so the guide can't go out of date.
class ReadmeTest < Minitest::Test
  README = File.expand_path('../README.md', __dir__)
  GUIDE = File.read(README)[/^## Reading an 810.*?(?=^## )/m]

  def test_examples_give_what_the_guide_says
    code = GUIDE.scan(/^```ruby\n(.*?)^```/m).join("\n").gsub(/^(.+?) +# => (.+)$/, 'assert_equal((\2), (\1))')

    Dir.chdir(TestHelper::FIXTURES_PATH) { instance_eval(code, README) }
    assert_equal GUIDE.scan('# => ').size, code.scan('assert_equal').size
  end

  def test_names_every_field
    EdiScanner::Base::Parser.subclasses.each do |parser|
      fields = parser::DEFAULTS.except(*EdiScanner::Base::Overrides::SETTINGS).each_value.flat_map(&:keys)

      assert_empty(fields.reject { |field| GUIDE.include?("`#{field}`") }, parser.name)
    end
  end
end
