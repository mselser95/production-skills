# frozen_string_literal: true

require 'simplecov'
SimpleCov.start do
  root File.expand_path('..', __dir__)
  cover 'lib/**/*.rb'
  enable_coverage :branch
  # Mutation testing is not part of this template (see PRACTICES.md); the compensation is a coverage
  # floor on lines AND branches, enforced on every run (SimpleCov exits non-zero below it).
  minimum_coverage line: 95, branch: 85
end

$LOAD_PATH.unshift(File.expand_path('../lib', __dir__))
require 'minitest/autorun'
require 'prop_check'
require 'stringio'
require 'rack/mock_request'
require 'svc/shell/composition'

module Fixtures
  TOKEN = 'test-token-0123456789'

  def self.config(extra = {})
    Svc::Shell::Config.load({ 'SVC_WRITE_TOKEN' => TOKEN }.merge(extra))
  end

  # One in-memory exporter for the whole run: the OpenTelemetry SDK is process-global.
  def self.exporter
    @exporter ||= OpenTelemetry::SDK::Trace::Export::InMemorySpanExporter.new
  end

  def self.build(extra = {})
    Svc::Shell::Composition.build(config(extra), io: StringIO.new, exporter: exporter)
  end
end
