# frozen_string_literal: true

require_relative 'lib/edi_scanner/version'

Gem::Specification.new do |spec|
  spec.name = 'edi_scanner'
  spec.version = EdiScanner::VERSION
  spec.authors = ['Jay']
  spec.summary = 'Read EDI 810, 832, 855 and 856 files into plain Ruby data'
  spec.description = 'Streams EDI invoices (810), price catalogs (832), order acknowledgements (855) ' \
                     'and ship notices (856). The 810, 855 and 856 have defaults for where each value is, ' \
                     'and an application can replace the ones that differ for a vendor.'
  spec.homepage = 'https://github.com/jay/edi_scanner'
  spec.license = 'MIT'
  spec.required_ruby_version = '>= 3.3.0'

  spec.files = Dir.glob('lib/**/*') + ['README.md', 'LICENSE', 'CHANGELOG.md']
  spec.require_paths = ['lib']

  # Exact amounts. Ruby 3.4 and later no longer include it by default.
  spec.add_dependency 'bigdecimal', '>= 3.1'

  # Development dependencies
  spec.add_development_dependency 'minitest', '~> 5.0'
  spec.add_development_dependency 'rake', '~> 13.0'
  spec.add_development_dependency 'rubocop', '~> 1.0'
  spec.metadata['rubygems_mfa_required'] = 'true'
end
