# frozen_string_literal: true

module Svc
  module Shell
    class UnknownMetric < StandardError; end

    # A small Prometheus text registry. The series are DECLARED up front (name, type, closed label
    # set) and mirror observability/emitted-metrics.yaml; an undeclared series or label raises.
    # Process-local by design: run one Puma process per instance (see README, "Concurrency").
    class Metrics
      Series = Struct.new(:type, :labels, :cells)

      NO_LABELS = Array.new(0, '').freeze

      DECLARED = {
        'svc_build_info' => { type: 'gauge', labels: %w[revision] },
        'svc_commands_total' => { type: 'counter', labels: %w[command outcome] },
        'svc_ledger_balance_minor' => { type: 'gauge', labels: NO_LABELS }
      }.freeze

      def initialize
        @lock = Mutex.new
        @series = DECLARED.transform_values { |d| Series.new(d.fetch(:type), d.fetch(:labels), {}) }
      end

      def set(name, value, labels = {})
        write(name, labels) { |_| value }
      end

      def increment(name, labels = {})
        write(name, labels) { |old| (old || 0) + 1 }
      end

      def render
        @lock.synchronize do
          @series.map { |name, s| render_series(name, s) }.join
        end
      end

      private

      def write(name, labels)
        series = @series.fetch(name) { raise UnknownMetric, "metric #{name} is not declared" }
        key = key_for(name, series, labels)
        @lock.synchronize { series.cells[key] = yield(series.cells[key]) }
      end

      def key_for(name, series, labels)
        given = labels.transform_keys(&:to_s)
        raise UnknownMetric, "metric #{name} takes labels #{series.labels.join(',')}" unless given.keys.sort == series.labels.sort

        series.labels.map { |l| [l, given.fetch(l).to_s] }.freeze
      end

      def render_series(name, series)
        header = "# TYPE #{name} #{series.type}\n"
        header + series.cells.map { |key, value| "#{name}#{label_text(key)} #{value}\n" }.join
      end

      def label_text(key)
        return '' if key.empty?

        pairs = key.map { |pair| "#{pair.fetch(0)}=\"#{escape(pair.fetch(1))}\"" }
        "{#{pairs.join(',')}}"
      end

      def escape(value)
        value.gsub(/[\\"\n]/) { |char| char == "\n" ? '\\n' : "\\#{char}" }
      end
    end
  end
end
