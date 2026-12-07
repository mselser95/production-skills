# frozen_string_literal: true

# The CHILD half of gates/run_tests.rb. It loads every test file and reports to the parent over inherited file descriptors:
# fd 3 (events out), fd 4 (the run's nonce, read once), fd 5 (the coverage directory the parent made, read once). Nothing is
# kept in a constant or a global: the nonce, the pipe and the reporter live in locals of one lambda, so test code that follows
# the pinned allowlist cannot name them. That is NOT a seal: code running in this process can still reach them (README, threat
# model); gates/run_tests.rb adds the pid check and a CANARY.
require 'json'
require 'minitest'
require 'simplecov'

lambda do |glob|
  nonce_in = IO.for_fd(4, 'r')
  nonce = nonce_in.read
  nonce_in.close
  cov_in = IO.for_fd(5, 'r')
  SimpleCov.coverage_dir(cov_in.read)
  cov_in.close
  # failures are counted AT THE MOMENT THEY ARE RAISED, before any test code (a teardown) can touch the result's own list; the
  # parent requires recorded == reported per test
  recorded = Hash.new(0)
  Minitest::Test.prepend(Module.new do
    define_method(:capture_exceptions) do |&body|
      super() do
        body.call
      rescue StandardError, Minitest::Assertion => e
        recorded["#{self.class}##{name}"] += 1 unless e.is_a?(Minitest::Skip)
        raise
      end
    end
  end)
  out = IO.for_fd(3, 'w')
  out.close_on_exec = true
  state = lambda do |result|
    return 'skip' if result.skipped?
    return 'pass' if result.passed?

    result.error? ? 'error' : 'fail'
  end
  reporter = Class.new(Minitest::AbstractReporter) do
    define_method(:record) do |result|
      key = "#{result.klass}##{result.name}"
      (@tests ||= []) << { 'test' => key, 'assertions' => result.assertions, 'status' => state.call(result), 'recorded' => recorded[key] }
    end
    define_method(:report) do
      out.puts(JSON.generate('event' => 'end', 'nonce' => nonce, 'pid' => Process.pid, 'tests' => @tests || []))
      out.flush
    end
  end.new
  out.puts(JSON.generate('event' => 'start', 'nonce' => nonce, 'pid' => Process.pid))
  out.flush
  Minitest.define_singleton_method(:plugin_verdict_init) { |_options| Minitest.reporter << reporter }
  Minitest.extensions << 'verdict'
  Dir[glob].each { |file| require file }
end.call(ARGV.shift)
