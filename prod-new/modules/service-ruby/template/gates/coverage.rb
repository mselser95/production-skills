# frozen_string_literal: true

# The coverage floor, in a pinned file (scripts/service-ruby-check.sh pins its sha256): developers edit
# test_helper.rb daily and must not be able to lower the floor from there.
# Mutation testing is not part of this template (see PRACTICES.md); the compensation is a floor on lines
# AND branches, enforced on every run (SimpleCov exits non-zero below it). Measured: 99.15 % lines, 94.66 %
# branches, so the floor keeps real margin (4 and 9 points) without being flaky.
require 'simplecov'

SimpleCov.start do
  root File.expand_path('..', __dir__)
  cover 'lib/**/*.rb'
  enable_coverage :branch
  minimum_coverage line: 95, branch: 85
end
