# frozen_string_literal: true

# verifies: units_ledger/zones_enforced
# verifies: units_ledger/domain_is_pure

require 'test_helper'

class TestBoundaries < Minitest::Test
  def test_the_zone_gate_finds_no_violation_in_lib
    out, ok = Sandbox.probe(:boundary)

    assert(ok, "probe failed: #{out}")
    assert_match(/^boundary: ok$/, out)
  end

  def test_core_and_orchestration_load_without_any_shell_file
    out, ok = Sandbox.probe(:shell_free)

    assert(ok, "probe failed: #{out}")
  end

  def test_core_alone_loads_without_orchestration_or_shell
    out, ok = Sandbox.probe(:core_alone)

    assert(ok, "probe failed: #{out}")
  end

  def test_every_lib_file_has_the_frozen_string_literal_comment
    assert_empty Sandbox.frozen_literal_gaps
  end
end
