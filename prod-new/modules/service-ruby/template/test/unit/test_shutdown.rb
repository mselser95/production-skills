# frozen_string_literal: true

# verifies: units_ledger/graceful_drain

require 'test_helper'
require 'json'

class TestShutdown < Minitest::Test
  def test_flips_readiness_first_then_hands_over_to_the_previous_handler
    handed = Queue.new
    order = []
    Signal.trap('USR2') { handed << :previous }
    lifecycle = Svc::Shell::Lifecycle.new
    io = StringIO.new
    sleeper = lambda do |seconds|
      order << [:slept, seconds, lifecycle.draining?]
    end
    Svc::Shell::Shutdown.install(lifecycle: lifecycle, log: Svc::Shell::Log.new(io, 'info'), delay: 2, signal: 'USR2', sleeper: sleeper)
    Process.kill('USR2', Process.pid)

    assert_equal :previous, Timeout.timeout(5) { handed.pop }
    assert_equal [[:slept, 2, true]], order
    assert_predicate lifecycle, :draining?
    assert_equal 'draining', JSON.parse(io.string)['msg']
  ensure
    Signal.trap('USR2', 'DEFAULT')
  end

  def test_a_zero_delay_does_not_sleep
    handed = Queue.new
    Signal.trap('USR2') { handed << :previous }
    sleeper = ->(_s) { flunk 'must not sleep' }
    Svc::Shell::Shutdown.install(lifecycle: Svc::Shell::Lifecycle.new, log: Svc::Shell::Log.new(StringIO.new, 'info'), delay: 0, signal: 'USR2',
                                 sleeper: sleeper)
    Process.kill('USR2', Process.pid)

    assert_equal :previous, Timeout.timeout(5) { handed.pop }
  ensure
    Signal.trap('USR2', 'DEFAULT')
  end
end
