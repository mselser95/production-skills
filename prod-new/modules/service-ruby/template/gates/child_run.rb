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
  # Minitest's own mutable tables are frozen before any test file loads
  %i[SETUP_METHODS TEARDOWN_METHODS PASSTHROUGH_EXCEPTIONS SIGNALS].each do |name|
    Minitest::Test.const_get(name).freeze if Minitest::Test.const_defined?(name)
  end
  # Failures are counted AT THE MOMENT THEY HAPPEN, from what Minitest itself recorded (the size of `failures` before and after
  # the wrapped call, so a later clear cannot undo it) and from every exception that passes through; the parent requires that
  # a test that recorded a failure is not reported as a pass, that every test went through this wrapper, and that it is still seated.
  recorded = Hash.new(0)
  ran = Hash.new(0)
  any_error = [Exception]
  passthrough = Minitest::Test::PASSTHROUGH_EXCEPTIONS
  wrapper = Module.new do
    define_method(:capture_exceptions) do |&body|
      key = "#{self.class}##{name}"
      ran[key] += 1
      before = failures.size
      begin
        super() do
          body.call
        rescue *any_error => e
          recorded[key] += 1 unless e.is_a?(Minitest::Skip) || passthrough.any? { |klass| e.is_a?(klass) }
          raise
        end
      ensure
        recorded[key] += [failures.size - before, 0].max
      end
    end
  end
  wrapper.freeze
  Minitest::Test.prepend(wrapper)
  sealed = lambda do
    owner = Minitest::Test.instance_method(:capture_exceptions).owner
    tables = %i[SETUP_METHODS TEARDOWN_METHODS PASSTHROUGH_EXCEPTIONS SIGNALS].all? do |name|
      !Minitest::Test.const_defined?(name) || Minitest::Test.const_get(name).frozen?
    end
    owner.equal?(wrapper) && wrapper.frozen? && tables
  end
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
      entry = { 'test' => key, 'assertions' => result.assertions, 'status' => state.call(result) }
      (@tests ||= []) << entry.merge('recorded' => recorded[key], 'ran' => ran[key])
    end
    define_method(:report) do
      tests = (@tests || []).map { |t| t.merge('sealed' => sealed.call) }
      out.puts(JSON.generate('event' => 'end', 'nonce' => nonce, 'pid' => Process.pid, 'tests' => tests))
      out.flush
    end
  end.new
  out.puts(JSON.generate('event' => 'start', 'nonce' => nonce, 'pid' => Process.pid))
  out.flush
  Minitest.define_singleton_method(:plugin_verdict_init) { |_options| Minitest.reporter << reporter }
  Minitest.extensions << 'verdict'
  Dir[glob].each { |file| require file }
end.call(ARGV.shift)
