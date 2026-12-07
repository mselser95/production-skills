# frozen_string_literal: true

# verifies: units_ledger/composition_wiring

require 'test_helper'

class TestComposition < Minitest::Test
  def test_build_wires_the_service_and_emits_build_info
    built = Fixtures.build('SVC_REVISION' => 'abc123')

    assert_includes built.metrics.render, 'svc_build_info{revision="abc123"} 1'
    assert_equal 200, Rack::MockRequest.new(built.app).get('/metrics').status
    assert_same built.app, built.app
    refute_predicate built.lifecycle, :draining?
  end

  def test_boot_builds_once_per_process
    ENV['SVC_WRITE_TOKEN'] = Fixtures::TOKEN
    require 'svc/shell/boot'

    assert_same Svc::Shell::Boot.built, Svc::Shell::Boot.built
  ensure
    ENV.delete('SVC_WRITE_TOKEN')
    Svc::Shell::Tracing.setup(otlp_endpoint: nil, revision: 'x', exporter: Fixtures.exporter)
  end
end
