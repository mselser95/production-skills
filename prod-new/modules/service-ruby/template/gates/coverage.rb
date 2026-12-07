# frozen_string_literal: true

# SimpleCov setup, in a pinned file (scripts/service-ruby-check.sh pins its sha256): developers edit test_helper.rb daily
# and must not be able to lower the floor or narrow the measured files from there. The floors live in
# gates/coverage_floor.rb.
require 'simplecov'
require_relative 'coverage_floor'

$LOAD_PATH.unshift(File.expand_path('../lib', __dir__))

SimpleCov.start do
  root File.expand_path('..', __dir__)
  # no coverage_dir here: gates/child_run.rb sets a directory the runner made (random name, passed on an fd)
  cover 'lib/**/*.rb'
  enable_coverage :branch
  minimum_coverage line: CoverageFloor::LINE, branch: CoverageFloor::BRANCH
end
