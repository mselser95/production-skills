# frozen_string_literal: true

# verifies: units_ledger/observability_contract

require 'test_helper'

class TestMetrics < Minitest::Test
  def test_counters_and_gauges_render_in_prometheus_text
    m = Svc::Shell::Metrics.new
    m.increment('svc_commands_total', { 'command' => 'deposit', 'outcome' => 'applied' })
    m.increment('svc_commands_total', { 'command' => 'deposit', 'outcome' => 'applied' })
    m.set('svc_ledger_balance_minor', 42)
    text = m.render

    assert_includes text, "# TYPE svc_commands_total counter\n"
    assert_includes text, "svc_commands_total{command=\"deposit\",outcome=\"applied\"} 2\n"
    assert_includes text, "svc_ledger_balance_minor 42\n"
  end

  def test_an_undeclared_series_or_label_set_raises
    m = Svc::Shell::Metrics.new
    assert_raises(Svc::Shell::UnknownMetric) { m.increment('svc_other') }
    assert_raises(Svc::Shell::UnknownMetric) { m.increment('svc_commands_total', { 'command' => 'x' }) }
    assert_raises(Svc::Shell::UnknownMetric) { m.increment('svc_commands_total', { 'command' => 'x', 'outcome' => 'y', 'z' => '1' }) }
  end

  def test_label_values_are_escaped
    m = Svc::Shell::Metrics.new
    m.set('svc_build_info', 1, { 'revision' => "a\"b\\c\nd" })

    assert_includes m.render, 'svc_build_info{revision="a\\"b\\\\c\\nd"} 1'
  end
end
