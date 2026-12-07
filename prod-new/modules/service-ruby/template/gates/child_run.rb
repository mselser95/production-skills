# frozen_string_literal: true

# The CHILD half of gates/run_tests.rb: it loads every test file and reports each result to the parent over an inherited
# file descriptor (3), signed with a nonce the parent sent over a pipe (fd 4) and that this file keeps in a local of the
# reporter. Test sources cannot reach either: they may not name IO, Kernel, ObjectSpace, Minitest (but Minitest::Test),
# instance_variable_get, send, method, define_method, eval ... (gates/boundary.rb, rule test-exit-green).
require 'json'
require 'minitest'

nonce_pipe = IO.for_fd(4, 'r')
NONCE = nonce_pipe.read.freeze
nonce_pipe.close
verdict_out = IO.for_fd(3, 'w')
verdict_out.close_on_exec = true

module Minitest
  class VerdictReporter < AbstractReporter
    def initialize(nonce, out)
      super()
      @nonce = nonce
      @out = out
      @tests = []
    end

    def record(result)
      @tests << { 'test' => "#{result.klass}##{result.name}", 'assertions' => result.assertions, 'status' => state(result) }
    end

    def report
      @out.puts(JSON.generate('nonce' => @nonce, 'tests' => @tests))
      @out.flush
    end

    private

    def state(result)
      return 'skip' if result.skipped?
      return 'pass' if result.passed?

      result.error? ? 'error' : 'fail'
    end
  end

  def self.plugin_verdict_init(_options)
    reporter << VerdictReporter.new(NONCE, VERDICT_OUT)
  end
end
VERDICT_OUT = verdict_out
Minitest.extensions << 'verdict'
Dir[ARGV.shift].each { |file| require file }
