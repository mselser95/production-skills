# frozen_string_literal: true

module Svc
  module Shell
    class UnknownMetric < StandardError; end

    # A small Prometheus text registry. The series are DECLARED up front (name, type, closed label
    # set) and mirror observability/emitted-metrics.yaml; an undeclared series or label raises.
    # Process-local by design: run one Puma process per instance (see README, "Concurrency").
    # Cumulative-on-render histogram: one bucket count per upper bound, a sum and a count.
    class Histogram
      attr_reader :counts, :sum, :count

      def initialize(bounds)
        @bounds = bounds
        @counts = Array.new(bounds.length + 1, 0)
        @sum = 0.0
        @count = 0
      end

      def observe(value)
        index = @bounds.index { |bound| value <= bound } || @bounds.length
        @counts[index] += 1
        @sum += value
        @count += 1
      end
    end

    class Metrics
      Series = Struct.new(:type, :labels, :cells)
      BUCKETS = [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 10.0].freeze

      NO_LABELS = Array.new(0, '').freeze

      DECLARED = {
        'svc_build_info' => { type: 'gauge', labels: %w[revision] },
        'svc_commands_total' => { type: 'counter', labels: %w[command outcome] },
        'svc_ledger_balance_minor' => { type: 'gauge', labels: NO_LABELS },
        'svc_http_request_duration_seconds' => { type: 'histogram', labels: %w[route] }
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

      def observe(name, value, labels = {})
        series = @series.fetch(name) { raise UnknownMetric, "metric #{name} is not declared" }
        raise UnknownMetric, "metric #{name} is not a histogram" unless series.type == 'histogram'

        key = key_for(name, series, labels)
        @lock.synchronize { (series.cells[key] ||= Histogram.new(BUCKETS)).observe(value) }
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
        return header + series.cells.map { |key, value| "#{name}#{label_text(key)} #{value}\n" }.join unless series.type == 'histogram'

        header + series.cells.map { |key, hist| render_histogram(name, key, hist) }.join
      end

      # Exposition: cumulative `_bucket` lines ending in le="+Inf", then `_sum` and `_count`.
      def render_histogram(name, key, hist)
        running = 0
        lines = (BUCKETS + [nil]).each_with_index.map do |bound, i|
          running += hist.counts.fetch(i)
          "#{name}_bucket#{label_text(key + [['le', bound ? format('%g', bound) : '+Inf']])} #{running}\n"
        end
        lines.join + "#{name}_sum#{label_text(key)} #{hist.sum}\n#{name}_count#{label_text(key)} #{hist.count}\n"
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
