# frozen_string_literal: true

# verifies: units_ledger/in_flight_drain

require 'test_helper'
require 'net/http'
require 'socket'

# A real Puma process under SIGTERM: a request in flight completes, readiness goes down first, and once the
# process has stopped new connections are refused.
class TestShutdownInflight < Minitest::Test
  HOST = '127.0.0.1'

  def free_port
    server = TCPServer.new(HOST, 0)
    server.addr[1].tap { server.close }
  end

  def get(port, path)
    Net::HTTP.get_response(URI("http://#{HOST}:#{port}#{path}"))
  rescue SystemCallError
    nil
  end

  def wait_until(seconds)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
    until yield
      raise 'timed out' if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep 0.05
    end
  end

  def test_a_request_in_flight_completes_readiness_drops_first_and_new_connections_are_refused
    port = free_port
    env = { 'SVC_PORT' => port.to_s, 'SVC_WRITE_TOKEN' => Fixtures::TOKEN, 'SVC_DRAIN_DELAY' => '1', 'SVC_SHUTDOWN_TIMEOUT' => '15' }
    config = File.expand_path('../support/puma_slow.rb', __dir__)
    pid = Process.spawn(env, 'bundle', 'exec', 'puma', '-C', config, %i[out err] => File::NULL)
    wait_until(30) { get(port, '/readyz')&.code == '200' }

    slow = Thread.new { get(port, '/slow') }
    sleep 0.4
    Process.kill('TERM', pid)
    drained = false
    wait_until(5) { drained = get(port, '/readyz')&.code == '503' }

    assert drained, 'readiness must go down while the listener is still open'

    assert_equal [200, "done\n"], [slow.value.code.to_i, slow.value.body]
    _, status = Timeout.timeout(20) { Process.wait2(pid) }

    assert_predicate status, :success?
    assert_raises(Errno::ECONNREFUSED) { TCPSocket.new(HOST, port).close }
  ensure
    begin
      Process.kill('KILL', pid) if pid && Process.waitpid(pid, Process::WNOHANG).nil?
    rescue Errno::ESRCH, Errno::ECHILD
      nil
    end
  end
end
