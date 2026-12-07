# frozen_string_literal: true

# verifies: units_ledger/trace_propagation

require 'test_helper'

class TestTracing < Minitest::Test
  TRACE = '0af7651916cd43dd8448eb211c80319c'
  PARENT = 'b7ad6b7169203331'

  def test_the_incoming_traceparent_is_continued_and_service_spans_nest_under_it
    Fixtures.exporter.reset
    client = Rack::MockRequest.new(Fixtures.build.app)
    client.post('/v1/deposit', 'HTTP_AUTHORIZATION' => "Bearer #{Fixtures::TOKEN}", 'HTTP_TRACEPARENT' => "00-#{TRACE}-#{PARENT}-01",
                               input: '{"id":"t1","amount":"1.00"}')
    spans = Fixtures.exporter.finished_spans
    http = spans.find { |s| s.name == 'svc.http.request' }
    deposit = spans.find { |s| s.name == 'svc.deposit' }

    refute_nil http
    refute_nil deposit
    assert_equal TRACE, http.hex_trace_id
    assert_equal PARENT, http.hex_parent_span_id
    assert_equal TRACE, deposit.hex_trace_id
    assert_equal http.hex_span_id, deposit.hex_parent_span_id
    assert_equal 'deposit', deposit.attributes['event_type']
  end

  def test_without_a_traceparent_a_new_trace_starts
    Fixtures.exporter.reset
    Rack::MockRequest.new(Fixtures.build.app).get('/healthz')
    span = Fixtures.exporter.finished_spans.find { |s| s.name == 'svc.http.request' }

    refute_equal TRACE, span.hex_trace_id
    assert_equal '0' * 16, span.hex_parent_span_id
  end

  def test_the_null_exporter_accepts_everything
    ex = Svc::Shell::Tracing::NullExporter.new
    ok = OpenTelemetry::SDK::Trace::Export::SUCCESS

    assert_equal [ok, ok, ok], [ex.export([]), ex.force_flush, ex.shutdown]
  end

  def test_setup_without_an_endpoint_uses_no_network_exporter
    tracing = Svc::Shell::Tracing.setup(otlp_endpoint: nil, revision: 'x')

    assert_equal 7, tracing.span('svc.deposit', {}) { 7 }
    Svc::Shell::Tracing.setup(otlp_endpoint: nil, revision: 'x', exporter: Fixtures.exporter)
  end
end
