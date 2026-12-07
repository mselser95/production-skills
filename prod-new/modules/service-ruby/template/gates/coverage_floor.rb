# frozen_string_literal: true

# The coverage floors, as constants in a pinned file read by BOTH gates/coverage.rb (SimpleCov enforces them inside the
# test process) and gates/run_tests.rb (which re-checks them from the runner's own output, because an exit code alone is
# not trusted). Mutation testing is not part of this template (see PRACTICES.md); the compensation is a floor on lines
# AND branches. Measured: 99.2 % lines, 95.1 % branches, so the floors keep real margin without being flaky.
module CoverageFloor
  LINE = 95
  BRANCH = 85
end
