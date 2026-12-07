# frozen_string_literal: true

# verifies: units_ledger/graceful_drain

require 'test_helper'
require 'json'

class TestShutdown < Minitest::Test
  def test_flips_readiness_first_then_hands_over_to_the_previous_handler
    order = []
    lifecycle = Svc::Shell::Lifecycle.new
    io = StringIO.new
    sleeper = lambda do |seconds|
      order << [:slept, seconds, lifecycle.draining?]
    end
    Sandbox.user2_chain do |handed|
      Svc::Shell::Shutdown.install(lifecycle: lifecycle, log: Svc::Shell::Log.new(io, 'info'), delay: 2, signal: 'USR2', sleeper: sleeper)
      Sandbox.send_user2

      assert_equal :previous, Sandbox.within(5) { handed.pop }
    end
    assert_equal [[:slept, 2, true]], order
    assert_predicate lifecycle, :draining?
    assert_equal 'draining', JSON.parse(io.string)['msg']
  end

  def test_a_zero_delay_does_not_sleep
    sleeper = ->(_s) { flunk 'must not sleep' }
    Sandbox.user2_chain do |handed|
      Svc::Shell::Shutdown.install(lifecycle: Svc::Shell::Lifecycle.new, log: Svc::Shell::Log.new(StringIO.new, 'info'), delay: 0,
                                   signal: 'USR2', sleeper: sleeper)
      Sandbox.send_user2

      assert_equal :previous, Sandbox.within(5) { handed.pop }
    end
  end
end
