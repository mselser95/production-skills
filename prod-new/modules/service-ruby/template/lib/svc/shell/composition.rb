# frozen_string_literal: true

require_relative '../orchestration/ledger_service'
require_relative 'config'
require_relative 'http_app'
require_relative 'lifecycle'
require_relative 'log'
require_relative 'memory_journal'
require_relative 'metrics'
require_relative 'recorder'
require_relative 'shutdown'
require_relative 'tracing'

module Svc
  module Shell
    # The composition root: the one place that knows every concrete class.
    module Composition
      Built = Struct.new(:app, :lifecycle, :log, :metrics, :config)

      def self.build(config, io: $stdout, exporter: nil, journal: MemoryJournal.new)
        metrics = Metrics.new
        metrics.set('svc_build_info', 1, { 'revision' => config.revision })
        tracing = Tracing.setup(otlp_endpoint: config.otlp_endpoint, revision: config.revision, exporter: exporter)
        lifecycle = Lifecycle.new
        service = Orchestration::LedgerService.new(journal: journal, recorder: Recorder.new(metrics: metrics, tracing: tracing))
        app = HttpApp.new(service: service, metrics: metrics, lifecycle: lifecycle, tracing: tracing, token: config.write_token)
        Built.new(app, lifecycle, Log.new(io, config.log_level), metrics, config)
      end
    end
  end
end
