# frozen_string_literal: true

# verifies: units_ledger/composition_wiring
# verifies: units_ledger/recovery_rebuild_from_log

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
    Sandbox.with_env('SVC_WRITE_TOKEN', Fixtures::TOKEN) do
      require 'svc/shell/boot'

      assert_same Svc::Shell::Boot.built, Svc::Shell::Boot.built
    end
  ensure
    Svc::Shell::Tracing.setup(otlp_endpoint: nil, revision: 'x', exporter: Fixtures.exporter)
  end

  class BrokenJournal
    def events = [nil]
    def append(_event) = nil
  end

  def test_build_refuses_to_construct_anything_over_a_corrupt_journal
    error = assert_raises(Svc::Core::CorruptJournal) do
      Svc::Shell::Composition.build(Fixtures.config, io: StringIO.new, exporter: Fixtures.exporter, journal: BrokenJournal.new)
    end

    assert_includes error.message, 'entry 0 '
  end
end
