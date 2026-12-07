# frozen_string_literal: true

# The test runner. The suite runs in a CHILD process (it loads every test file of every lane in one process so
# SimpleCov measures the whole suite). The PARENT does not trust the child's exit code alone: it parses
# the child's own summary and fails unless runs > 0, assertions > 0, failures = errors = skips = 0, and line and branch
# coverage are at or above the pinned floors in gates/coverage_floor.rb. A test that exits early, swallows the exit
# status or lowers a threshold therefore cannot produce a green run (parser rules also forbid those constructs in test
# sources: gates/boundary.rb, rule test-exit-green).
require 'open3'
require 'rbconfig'
require_relative 'coverage_floor'

# the child gets its code and the glob as arguments and leaves ARGV empty, so Minitest sees no option
child = 'Dir[ARGV.shift].sort.each { |file| require file }'
glob = File.expand_path('../test/**/test_*.rb', __dir__)
out, status = Open3.capture2e(RbConfig.ruby, '-Ilib', '-Itest', '-e', child, glob)
puts out
problems = []
problems << "the test process exited #{status.exitstatus.inspect}" unless status.success?
summary = out.scan(/^(\d+) runs, (\d+) assertions, (\d+) failures, (\d+) errors, (\d+) skips$/).last
if summary.nil?
  problems << 'no Minitest summary line: the run ended before it reported'
else
  runs, assertions, failures, errors, skips = summary.map(&:to_i)
  problems << "runs=#{runs}" unless runs.positive?
  problems << "assertions=#{assertions}" unless assertions.positive?
  problems << "failures=#{failures} errors=#{errors} skips=#{skips} (all must be 0)" unless [failures, errors, skips].all?(&:zero?)
end
{ 'Line' => CoverageFloor::LINE, 'Branch' => CoverageFloor::BRANCH }.each do |kind, floor|
  pct = out[%r{^#{kind} coverage: \d+ / \d+ \(([\d.]+)%\)$}, 1]
  problems << "no #{kind.downcase} coverage report" if pct.nil?
  problems << "#{kind.downcase} coverage #{pct}% is below the pinned floor #{floor}%" if pct && pct.to_f < floor
end
if problems.empty?
  puts "run_tests: ok (#{summary[0]} runs, #{summary[1]} assertions, coverage at or above #{CoverageFloor::LINE}/#{CoverageFloor::BRANCH})"
else
  problems.each { |p| puts "FAIL run_tests: #{p}" }
  exit 1
end
