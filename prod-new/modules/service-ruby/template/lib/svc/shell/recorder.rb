# frozen_string_literal: true

module Svc
  module Shell
    # The orchestration's recorder port, backed by the metrics registry and the tracer.
    class Recorder
      def initialize(metrics:, tracing:)
        @metrics = metrics
        @tracing = tracing
      end

      def count(command, outcome)
        @metrics.increment('svc_commands_total', { 'command' => command, 'outcome' => outcome })
      end

      def balance(minor)
        @metrics.set('svc_ledger_balance_minor', minor)
      end

      def span(name, attributes)
        @tracing.span(name, attributes) { yield }
      end
    end
  end
end
