# frozen_string_literal: true

# Loads every test file of every lane (test/unit, test/contract, test/architecture) into one process so
# SimpleCov measures the whole suite and enforces its floor once.
Dir[File.expand_path('../test/**/test_*.rb', __dir__)].each { |file| require file }
