# frozen_string_literal: true

# verifies: units_ledger/zones_enforced

require 'test_helper'

# Drives gates/run_tests.rb (the real one, copied) against small hostile suites (test/support/suites.rb). Each hostile suite must
# be RED with its message, and each has a check that makes the difference: with exactly that check DISABLED (a driver prepends
# an override on the named method, test/support/mutant_driver.rb) the same suite must turn GREEN. That is behavioural: it proves
# the check is exercised, and a renamed method fails the driver loudly instead of passing quietly.
class TestRunTestsGate < Minitest::Test
  ABSORBED = { test_a: Suites::HONEST_A, test_b: Suites::BROKEN_B }.freeze
  HONEST = { test_a: Suites::HONEST_A, test_b: Suites::HONEST_B }.freeze
  OK = /run_tests: ok/
  LEFT = /no signed verdict|the test process exited/
  CLEARED_BY = Suites::Clearers::RAISES.keys.to_h { |kind| [kind, { test_a: Suites::HONEST_A, test_b: Suites.clearing(kind) }] }.freeze
  CASES = {
    cleared_not_implemented: [{ tests: CLEARED_BY.fetch(:not_implemented) }, /raised a failure but report a pass/],
    cleared_not_implemented_off: [{ tests: CLEARED_BY.fetch(:not_implemented), disable: %i[record] }, OK],
    cleared_script_error: [{ tests: CLEARED_BY.fetch(:script_error) }, /raised a failure but report a pass/],
    cleared_security_error: [{ tests: CLEARED_BY.fetch(:security_error) }, /raised a failure but report a pass/],
    cleared_custom_exception: [{ tests: CLEARED_BY.fetch(:custom_exception) }, /raised a failure but report a pass/],
    unseated_wrapper: [{ tests: { test_a: Suites::HONEST_A, test_b: Suites::UNSEATS_B } }, /pinned capture_exceptions wrapper/],
    unseated_wrapper_off: [{ tests: { test_a: Suites::HONEST_A, test_b: Suites::UNSEATS_B }, disable: %i[wrapper protocol] }, OK],
    run_override: [{ tests: ABSORBED.merge(test_z: Suites::RUN_OVERRIDE) }, /module\): (.*, )?run\b/],
    run_override_off: [{ tests: ABSORBED.merge(test_z: Suites::RUN_OVERRIDE), disable: %i[protocol] }, OK],
    prepend_only: [{ tests: HONEST.merge(test_z: Suites::PREPENDS_ONLY) }, /module\): .*ancestors/],
    prepend_only_off: [{ tests: HONEST.merge(test_z: Suites::PREPENDS_ONLY), disable: %i[protocol] }, OK],
    frozen_tables: [{ tests: { test_a: Suites::HONEST_A, test_b: Suites::FROZEN_TABLES_B } }, /not passing: TestB#test_tables=error/],
    absorbed_run_protocol: [{ tests: ABSORBED.merge(test_z: Suites::ABSORB) }, /never went through the pinned capture_exceptions wrapper/],
    absorbed_run_protocol_off: [{ tests: ABSORBED.merge(test_z: Suites::ABSORB), disable: %i[wrapper] }, OK],
    absorbed_adaptively: [{ tests: ABSORBED.merge(test_z: Suites::ABSORB_ADAPTIVE) }, /never went through the pinned capture_exceptions wrapper/],
    absorbed_everywhere: [{ tests: ABSORBED.merge(test_z: Suites::ABSORB_ALL) }, /no assertions ran|below the pinned floor/],
    broken_unabsorbed: [{ tests: ABSORBED }, /1 test\(s\) not passing: TestB#test_broken=fail/],
    writes_gates: [{ tests: { test_a: Suites::HONEST_A, test_b: Suites::WRITES_GATES_B } }, /the suite modified files of the unit/],
    interrupt: [{ tests: { test_a: Suites::LEAVING.fetch(:interrupt), test_b: Suites::HONEST_B } }, LEFT],
    system_exit: [{ tests: { test_a: Suites::LEAVING.fetch(:system_exit), test_b: Suites::HONEST_B } }, LEFT],
    exit_zero: [{ tests: { test_a: Suites::LEAVING.fetch(:exit_zero), test_b: Suites::HONEST_B } }, LEFT],
    signal: [{ tests: { test_a: Suites::LEAVING.fetch(:signal), test_b: Suites::HONEST_B } }, LEFT],
    control: [{ tests: HONEST }, /run_tests: ok .*canary: the suite failed on a broken core/],
    wrong_nonce: [{ tests: { test_a: Suites.forger(:wrong_nonce), test_b: Suites::HONEST_B } }, /no signed verdict/],
    wrong_nonce_off: [{ tests: { test_a: Suites.forger(:wrong_nonce), test_b: Suites::HONEST_B }, disable: %i[nonce canary] }, OK],
    forked_writer: [{ tests: { test_a: Suites.forger(:forked), test_b: Suites::HONEST_B } }, /no signed verdict/],
    forked_writer_off: [{ tests: { test_a: Suites.forger(:forked), test_b: Suites::HONEST_B }, disable: %i[pid canary] }, OK],
    missing_end: [{ tests: { test_a: Suites.forger(:leave), test_b: Suites::HONEST_B } }, /no signed verdict/],
    forged_verdict: [{ tests: { test_a: Suites.forger(:right), test_b: Suites::HONEST_B } }, /the test run cannot fail/],
    forged_verdict_off: [{ tests: { test_a: Suites.forger(:right), test_b: Suites::HONEST_B }, disable: %i[canary] }, OK],
    hidden_test: [{ tests: { test_a: Suites::HONEST_A, test_b: Suites::HIDDEN_B } }, /ran 2 tests, the test files declare 3/],
    hidden_test_off: [{ tests: { test_a: Suites::HONEST_A, test_b: Suites::HIDDEN_B }, disable: %i[set] }, OK],
    undeclared_test: [{ tests: { test_a: Suites::HONEST_A, test_b: Suites::EXTRA_B } }, /ran 3 tests, the test files declare 2/],
    undeclared_test_off: [{ tests: { test_a: Suites::HONEST_A, test_b: Suites::EXTRA_B }, disable: %i[set] }, OK],
    low_coverage: [{ tests: HONEST, extra: Suites::UNUSED }, /exited 2|below the pinned floor/],
    asserts_nothing: [{ tests: { test_a: Suites::WEAK_A } }, /the test run cannot fail/],
    asserts_nothing_off: [{ tests: { test_a: Suites::WEAK_A }, disable: %i[canary] }, OK],
    writes_tree: [{ tests: { test_a: Suites::HONEST_A, test_b: Suites::WRITES_TREE_B } }, /the suite modified files of the unit/],
    writes_tree_off: [{ tests: { test_a: Suites::HONEST_A, test_b: Suites::WRITES_TREE_B }, disable: %i[tree] }, OK]
  }.freeze

  def outcomes
    Sandbox.memo(:run_tests_gate) { Sandbox.parallel_map(CASES.keys, 4) { |name| [name, Sandbox.judge_suite(CASES.fetch(name).first)] }.to_h }
  end

  # [red case, the same case with its check disabled]
  def check(name, expect_ok)
    out, ok = outcomes.fetch(name)

    assert_match(CASES.fetch(name).last, out)
    assert_equal expect_ok, ok, out[-400..]
  end

  def test_an_honest_suite_passes_and_its_canary_fails_it_on_a_broken_core
    check(:control, true)
  end

  def test_a_verdict_with_the_wrong_nonce_is_refused_and_green_without_the_nonce_check
    check(:wrong_nonce, false)
    check(:wrong_nonce_off, true)
  end

  def test_a_verdict_written_by_another_process_is_refused_and_green_without_the_pid_check
    check(:forked_writer, false)
    check(:forked_writer_off, true)
  end

  def test_a_missing_end_of_run_event_is_refused
    check(:missing_end, false)
  end

  def test_a_hidden_or_an_undeclared_test_is_refused_and_green_without_the_set_check
    %i[hidden_test undeclared_test].each do |name|
      check(name, false)
      check(:"#{name}_off", true)
    end
  end

  def test_coverage_below_the_floor_is_refused_and_the_floor_check_has_teeth
    check(:low_coverage, false)

    assert_empty Sandbox.coverage_problems(95.0, 85.0)
    refute_empty Sandbox.coverage_problems(94.9, 100.0)
    refute_empty Sandbox.coverage_problems(100.0, 84.9)
  end

  def test_a_forged_all_pass_verdict_with_the_right_nonce_and_pid_is_caught_by_the_canary_alone
    check(:forged_verdict, false)
    check(:forged_verdict_off, true)
  end

  def test_a_suite_that_asserts_nothing_about_the_core_is_caught_by_the_canary
    check(:asserts_nothing, false)
    check(:asserts_nothing_off, true)
  end

  def test_a_suite_that_writes_into_the_tree_is_refused_and_green_without_the_tree_check
    check(:writes_tree, false)
    check(:writes_tree_off, true)
  end

  # The run protocol cannot be overridden from a second file: the runner ALONE is green on both attacks (so the gate on test
  # sources is the control), and the source gate is red on the very same files.
  def test_a_test_file_that_absorbs_a_failing_test_is_red_for_the_source_gate_and_for_the_runner
    %i[absorbed_run_protocol absorbed_adaptively].each { |name| check(name, false) }
    check(:absorbed_run_protocol_off, true)
    both = { test_a: Suites::HONEST_A, test_b: Suites::BROKEN_B }
    [Suites::ABSORB, Suites::ABSORB_ADAPTIVE].each do |text|
      found = Sandbox.boundary_of_suite(tests: both.merge(test_z: text))

      assert(found.any? { |f| f.include?('[reopen TestB]') }, "not caught: #{found.inspect}")
      assert(found.any? { |f| f.include?('[def capture_exceptions]') }, "not caught: #{found.inspect}")
    end
    check(:broken_unabsorbed, false)
  end

  def test_a_suite_that_absorbs_every_test_is_red_for_the_runner_too
    check(:absorbed_everywhere, false)
  end

  def test_leaving_the_run_from_a_test_never_turns_it_green
    %i[interrupt system_exit exit_zero signal].each { |name| check(name, false) }
  end

  def test_a_test_that_writes_into_the_gates_is_caught_by_the_tree_digest
    check(:writes_gates, false)
  end

  # the sixth and seventh reviews: a teardown that clears `failures` (spelled with no visible name) turns a red test green. Layer 2 (the
  # child counts what Minitest recorded when it happened, whatever the exception class) is red for the runner ALONE and green with
  # that check off; layer 1 (the source gate) is red on the same files.
  def test_a_test_that_clears_its_own_failures_is_red_for_the_runner_whatever_the_exception_and_for_the_source_gate
    %i[cleared_not_implemented cleared_script_error cleared_security_error cleared_custom_exception].each { |name| check(name, false) }
    check(:cleared_not_implemented_off, true)
    found = Sandbox.boundary_of_suite(tests: CLEARED_BY.fetch(:not_implemented))

    assert(found.any? { |f| f.include?('[block-pass]') }, "not caught: #{found.inspect}")
    assert(found.any? { |f| f.include?('[literal failures]') }, "not caught: #{found.inspect}")
  end

  def test_an_unseated_wrapper_or_an_unfrozen_table_is_red
    check(:unseated_wrapper, false)
    check(:unseated_wrapper_off, true)
    check(:frozen_tables, false)
  end

  # the reviewer's remaining warning: `run` overridden by a prepended module that swallows the body is invisible to the wrapper's
  # owner check; the recorded run protocol sees it. Runner alone (layer 1 not involved); the new check, off, turns the row green.
  def test_an_overridden_run_or_a_module_prepended_in_front_of_the_wrapper_is_red_and_green_without_the_protocol_check
    check(:run_override, false)
    check(:run_override_off, true)
    check(:prepend_only, false)
    check(:prepend_only_off, true)
  end
end
