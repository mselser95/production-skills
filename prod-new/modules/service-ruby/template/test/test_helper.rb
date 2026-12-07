# frozen_string_literal: true

require_relative '../gates/coverage'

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
