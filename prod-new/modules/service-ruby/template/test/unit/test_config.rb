# frozen_string_literal: true

# verifies: units_ledger/refuses_bad_config

require 'test_helper'

class TestConfig < Minitest::Test
  C = Svc::Shell::Config

  def test_defaults_and_overrides
    config = Fixtures.config('SVC_PORT' => '9090', 'SVC_PUMA_THREADS' => '3')

    assert_equal 9090, config.port
    assert_equal 3, config.threads
    assert_equal 0, config.workers
    assert_equal '127.0.0.1', config.host
    assert_predicate config, :frozen?
  end

  def test_the_error_names_the_variable_and_never_the_rejected_value
    {
      'SVC_PORT' => 'secret-port', 'SVC_PUMA_WORKERS' => '-1', 'SVC_LOG_LEVEL' => 'shout',
      'SVC_REVISION' => 'a b', 'SVC_DRAIN_DELAY' => '1e3', 'SVC_SHUTDOWN_TIMEOUT' => '0', 'SVC_HOST' => ''
    }.each do |name, value|
      error = assert_raises(Svc::Shell::ConfigError) { Fixtures.config(name => value) }
      assert_includes error.message, name
      refute_includes error.message, value if value.length > 3
    end
  end

  def test_the_drain_delay_must_leave_room_inside_the_shutdown_timeout
    error = assert_raises(Svc::Shell::ConfigError) { Fixtures.config('SVC_DRAIN_DELAY' => '30', 'SVC_SHUTDOWN_TIMEOUT' => '30') }
    assert_includes error.message, 'SVC_DRAIN_DELAY'
    assert_equal 29, Fixtures.config('SVC_DRAIN_DELAY' => '29', 'SVC_SHUTDOWN_TIMEOUT' => '30').drain_delay
  end

  def test_the_write_token_is_required_and_never_echoed
    assert_raises(Svc::Shell::ConfigError) { C.load({}) }
    error = assert_raises(Svc::Shell::ConfigError) { C.load('SVC_WRITE_TOKEN' => 'short') }
    refute_includes error.message, 'short'
  end

  def test_from_process_reads_the_environment
    ENV['SVC_WRITE_TOKEN'] = Fixtures::TOKEN

    assert_equal 8080, C.from_process.port
  ensure
    ENV.delete('SVC_WRITE_TOKEN')
  end
end
