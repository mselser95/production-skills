# frozen_string_literal: true

# verifies: units_ledger/in_flight_drain

require 'test_helper'

# A real Puma process under SIGTERM: a request in flight completes, readiness goes down first, and once the
# process has stopped new connections are refused.
class TestShutdownInflight < Minitest::Test
  def test_a_request_in_flight_completes_readiness_drops_first_and_new_connections_are_refused
    Sandbox.server(token: Fixtures::TOKEN, drain_delay: '1', shutdown_timeout: '15') do |srv|
      Sandbox.wait_until(30) { srv.get('/readyz')&.code == '200' }
      slow = Sandbox.async { srv.get('/slow') }
      sleep 0.4
      srv.term
      drained = Sandbox.wait_until(5) { srv.get('/readyz')&.code == '503' }

      assert drained, 'readiness must go down while the listener is still open'
      assert_equal [200, "done\n"], [slow.value.code.to_i, slow.value.body]
      assert_predicate srv.finish(20), :success?
      assert_predicate srv, :refused?
    end
  end
end
