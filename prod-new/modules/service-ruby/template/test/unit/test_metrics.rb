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

  def test_a_histogram_exposes_cumulative_buckets_sum_and_count
    m = Svc::Shell::Metrics.new
    [0.25, 0.5, 16.0].each { |v| m.observe('svc_http_request_duration_seconds', v, { 'route' => 'balance' }) }
    text = m.render

    assert_includes text, "# TYPE svc_http_request_duration_seconds histogram\n"
    assert_includes text, "svc_http_request_duration_seconds_bucket{route=\"balance\",le=\"0.1\"} 0\n"
    assert_includes text, "svc_http_request_duration_seconds_bucket{route=\"balance\",le=\"0.25\"} 1\n"
    assert_includes text, "svc_http_request_duration_seconds_bucket{route=\"balance\",le=\"0.5\"} 2\n"
    assert_includes text, "svc_http_request_duration_seconds_bucket{route=\"balance\",le=\"10\"} 2\n"
    assert_includes text, "svc_http_request_duration_seconds_bucket{route=\"balance\",le=\"+Inf\"} 3\n"
    assert_includes text, "svc_http_request_duration_seconds_sum{route=\"balance\"} 16.75\n"
    assert_includes text, "svc_http_request_duration_seconds_count{route=\"balance\"} 3\n"
  end

  def test_histogram_buckets_are_monotone_and_end_at_the_count
    PropCheck.forall(PropCheck::Generators.array(PropCheck::Generators.choose(0..20_000), max: 30)) do |millis|
      m = Svc::Shell::Metrics.new
      millis.each { |ms| m.observe('svc_http_request_duration_seconds', ms / 1000.0, { 'route' => 'x' }) }
      counts = m.render.lines.grep(/_bucket/).map { |l| l.split.last.to_i }

      assert_equal counts.sort, counts
      assert_equal millis.length, counts.last unless millis.empty?
    end
  end

  def test_observe_refuses_a_non_histogram_and_an_undeclared_series
    m = Svc::Shell::Metrics.new
    assert_raises(Svc::Shell::UnknownMetric) { m.observe('svc_commands_total', 1.0, { 'command' => 'a', 'outcome' => 'b' }) }
    assert_raises(Svc::Shell::UnknownMetric) { m.observe('svc_other', 1.0) }
  end
end
