# frozen_string_literal: true

require 'opentelemetry/sdk'
require 'opentelemetry/exporter/otlp'

module Svc
  module Shell
    # OpenTelemetry traces (stable signal). Metrics use Shell::Metrics: the Ruby metrics SDK is
    # still in development (see PRACTICES.md). Orchestration spans go through #span (the recorder
    # port); the HTTP layer extracts the W3C traceparent and wraps each request.
    class Tracing
      # Accepts every span and keeps nothing: the exporter when no endpoint is configured.
      class NullExporter
        def export(_spans, **_options)
          OpenTelemetry::SDK::Trace::Export::SUCCESS
        end

        def force_flush(**_options)
          OpenTelemetry::SDK::Trace::Export::SUCCESS
        end

        def shutdown(**_options)
          OpenTelemetry::SDK::Trace::Export::SUCCESS
        end
      end

      def self.setup(otlp_endpoint:, revision:, service_name: 'svc', exporter: nil)
        chosen = exporter || (otlp_endpoint ? OpenTelemetry::Exporter::OTLP::Exporter.new : NullExporter.new)
        processor = if exporter || !otlp_endpoint
                      OpenTelemetry::SDK::Trace::Export::SimpleSpanProcessor.new(chosen)
                    else
                      OpenTelemetry::SDK::Trace::Export::BatchSpanProcessor.new(chosen)
                    end
        OpenTelemetry::SDK.configure do |c|
          c.service_name = service_name
          c.service_version = revision
          c.add_span_processor(processor)
        end
        new(OpenTelemetry.tracer_provider.tracer('svc', revision))
      end

      def self.shutdown
        OpenTelemetry.tracer_provider.shutdown
      end

      def initialize(tracer)
        @tracer = tracer
      end

      def span(name, attributes = {})
        @tracer.in_span(name, attributes: attributes) { yield }
      end

      # Continue the caller's trace from a Rack env (traceparent / tracestate), or start a new one.
      def server_span(env, name)
        context = OpenTelemetry.propagation.extract(env, getter: OpenTelemetry::Common::Propagation.rack_env_getter)
        OpenTelemetry::Context.with_current(context) do
          @tracer.in_span(name, kind: :server) { yield }
        end
      end
    end
  end
end
