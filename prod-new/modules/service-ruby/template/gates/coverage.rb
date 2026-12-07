# frozen_string_literal: true

# SimpleCov setup, in a pinned file (scripts/service-ruby-check.sh pins its sha256): developers edit test_helper.rb daily
# and must not be able to lower the floor or narrow the measured files from there. The floors live in
# gates/coverage_floor.rb.
require 'simplecov'
require_relative 'coverage_floor'

SimpleCov.start do
  root File.expand_path('..', __dir__)
  # the runner (gates/run_tests.rb) passes a directory it owns and reads the result file from there
  coverage_dir ENV.fetch('SVC_COVERAGE_DIR', 'coverage')
  cover 'lib/**/*.rb'
  enable_coverage :branch
  minimum_coverage line: CoverageFloor::LINE, branch: CoverageFloor::BRANCH
end
