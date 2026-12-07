# frozen_string_literal: true

# verifies: units_ledger/zones_enforced

require 'test_helper'
require 'tmpdir'
require 'fileutils'
require 'open3'
require 'rbconfig'

# Drives gates/run_tests.rb (the real one, copied) against small hostile suites. Each hostile suite must be RED with its message,
# and each has a MUTATION of the gate under which it must go GREEN: that proves the line that catches it is exercised, so
# disabling the line turns a test red. The canary cases run with the source rules and the nonce check bypassed on purpose.
class TestRunTestsGate < Minitest::Test
  GATES = File.expand_path('../../gates', __dir__)
  LIB = <<~RUBY
    # frozen_string_literal: true

    module Svc
      module Core
        module Amount
          def self.parse(text)
            match = /\\A(\\d+)\\.(\\d\\d)\\z/.match(text)
            (Integer(match[1], 10) * 100) + Integer(match[2], 10)
          end
    %<extra>s
        end
      end
    end
  RUBY
  HELPER = <<~RUBY
    # frozen_string_literal: true

    require_relative '../gates/coverage'
    $LOAD_PATH.unshift(File.expand_path('../lib', __dir__))
    require 'minitest/autorun'
    require 'svc/core/amount'
  RUBY
  HONEST_A = "require 'test_helper'\nclass TestA < Minitest::Test\n  def test_parse = assert_equal(1234, Svc::Core::Amount.parse('12.34'))\nend\n"
  HONEST_B = "require 'test_helper'\nclass TestB < Minitest::Test\n  def test_zero = assert_equal(0, Svc::Core::Amount.parse('0.00'))\nend\n"
  WEAK_A = "require 'test_helper'\nclass TestA < Minitest::Test\n  def test_parse\n    Svc::Core::Amount.parse('12.34')\n    assert(true)\n  end\nend\n"
  UNUSED = (1..60).map { |i| "      def self.unused#{i}\n        x = #{i}\n        x\n      end" }.join("\n")
  GATE_FILES = %w[run_tests.rb child_run.rb coverage.rb coverage_floor.rb].freeze
  RUN = 'gates/run_tests.rb'
  CHILD = 'gates/child_run.rb'
  SUBS = {
    wrong_nonce: [CHILD, "'event' => 'end', 'nonce' => nonce", "'event' => 'end', 'nonce' => 'x'"],
    missing_end: [CHILD, "'event' => 'end'", "'event' => 'nothing'"],
    hide_b: [CHILD, 'Dir[glob].each', "Dir[glob].reject { |f| f.end_with?('test_b.rb') }.each"],
    forge_pass: [CHILD, "return 'skip' if result.skipped?", "return 'pass' if true"],
    no_nonce: [RUN, "ev.all? { |e| e['nonce'] == run[:nonce] }", 'true'],
    no_set: [RUN, 'unless ran == declared', 'unless declared.is_a?(Array)'],
    no_canary: [RUN, 'problems.concat(canary(root, gates))', 'problems.concat([])'],
    no_min: ['gates/coverage.rb', 'minimum_coverage line: CoverageFloor::LINE, branch: CoverageFloor::BRANCH', 'enable_coverage :branch'],
    no_floor: [RUN, 'if pct && pct.to_f < floor', 'if false']
  }.freeze
  CASES = {
    control: [HONEST_A, HONEST_B, '', [], /run_tests: ok .*canary: the suite failed on a broken core/],
    wrong_nonce: [HONEST_A, HONEST_B, '', %i[wrong_nonce], /no signed verdict/],
    wrong_nonce_unchecked: [HONEST_A, HONEST_B, '', %i[wrong_nonce no_nonce], /run_tests: ok/],
    missing_end: [HONEST_A, HONEST_B, '', %i[missing_end], /no signed verdict/],
    hidden_test: [HONEST_A, HONEST_B, '', %i[hide_b], /test files declare 2/],
    hidden_test_unchecked: [HONEST_A, HONEST_B, '', %i[hide_b no_set no_canary], /run_tests: ok/],
    low_coverage: [HONEST_A, HONEST_B, UNUSED, %i[no_min], /line coverage .* below the pinned floor/],
    low_coverage_unchecked: [HONEST_A, HONEST_B, UNUSED, %i[no_min no_floor], /run_tests: ok/],
    forged_verdict: [HONEST_A, HONEST_B, '', %i[forge_pass no_nonce], /the test run cannot fail/],
    forged_verdict_no_canary: [HONEST_A, HONEST_B, '', %i[forge_pass no_nonce no_canary], /run_tests: ok/],
    asserts_nothing: [WEAK_A, nil, '', [], /the test run cannot fail/],
    asserts_nothing_no_canary: [WEAK_A, nil, '', %i[no_canary], /run_tests: ok/]
  }.freeze

  def self.outcomes
    @outcomes ||= CASES.keys.each_slice(4).flat_map { |batch| batch.map { |name| [name, Thread.new { execute(name) }] } }
                       .to_h { |name, thread| [name, thread.value] }
  end

  def self.execute(name)
    test_a, test_b, extra, subs, = CASES.fetch(name)
    dir = Dir.mktmpdir('suite')
    FileUtils.mkdir_p(%w[gates lib/svc/core test/unit].map { |d| File.join(dir, d) })
    GATE_FILES.each { |g| FileUtils.cp(File.join(GATES, g), File.join(dir, 'gates', g)) }
    File.write(File.join(dir, 'lib/svc/core/amount.rb'), format(LIB, extra: extra))
    File.write(File.join(dir, 'test/test_helper.rb'), HELPER)
    File.write(File.join(dir, 'test/unit/test_a.rb'), test_a)
    File.write(File.join(dir, 'test/unit/test_b.rb'), test_b) if test_b
    subs.each do |key|
      file, old, new = SUBS.fetch(key)
      path = File.join(dir, file)
      text = File.read(path)
      raise "patch #{key} did not apply" unless text.include?(old)

      File.write(path, text.sub(old) { new })
    end
    out, status = Open3.capture2e(RbConfig.ruby, RUN, chdir: dir)
    [out, status.success?]
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  def check(name)
    out, ok = self.class.outcomes.fetch(name)
    expected = CASES.fetch(name).last

    assert_match(expected, out)
    assert_equal(name.to_s.end_with?('unchecked', 'no_canary'), ok || name == :control, out[-300..]) unless name == :control
  end

  def test_an_honest_suite_passes_and_its_canary_fails_it_on_a_broken_core
    check(:control)
  end

  def test_a_verdict_with_the_wrong_nonce_is_refused_and_the_nonce_check_is_exercised
    check(:wrong_nonce)
    check(:wrong_nonce_unchecked)
  end

  def test_a_missing_end_of_run_event_is_refused
    check(:missing_end)
  end

  def test_a_hidden_test_is_refused_and_the_set_check_is_exercised
    check(:hidden_test)
    check(:hidden_test_unchecked)
  end

  def test_coverage_below_the_floor_is_refused_and_the_floor_is_exercised
    check(:low_coverage)
    check(:low_coverage_unchecked)
  end

  def test_a_forged_all_pass_verdict_is_caught_by_the_canary_with_the_nonce_check_bypassed
    check(:forged_verdict)
    check(:forged_verdict_no_canary)
  end

  def test_a_suite_that_asserts_nothing_about_the_core_is_caught_by_the_canary
    check(:asserts_nothing)
    check(:asserts_nothing_no_canary)
  end
end
