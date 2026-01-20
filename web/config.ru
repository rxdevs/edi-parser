# frozen_string_literal: true

require_relative 'app'

use Rack::CommonLogger, $stdout

run EdiDebugApp.freeze.app
