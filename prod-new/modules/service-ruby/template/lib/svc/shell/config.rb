# frozen_string_literal: true

module Svc
  module Shell
    class ConfigError < StandardError; end

    # The ONLY place the process environment is read (gates/boundary.rb refuses ENV anywhere else).
    # Validated once at start; an error names the variable and never the rejected value.
    class Config
      DEFAULTS = {
        'SVC_HOST' => '127.0.0.1',
        'SVC_PORT' => '8080',
        'SVC_REVISION' => 'dev',
        'SVC_LOG_LEVEL' => 'info',
        'SVC_PUMA_WORKERS' => '0',
        'SVC_PUMA_THREADS' => '5',
        'SVC_DRAIN_DELAY' => '0',
        'SVC_SHUTDOWN_TIMEOUT' => '25'
      }.freeze
      LEVELS = %w[debug info warn error].freeze

      attr_reader :host, :port, :revision, :log_level, :write_token, :workers, :threads,
                  :drain_delay, :shutdown_timeout, :otlp_endpoint

      def self.from_process
        load(ENV.to_h)
      end

      def self.load(env)
        new(DEFAULTS.merge(env.slice('SVC_WRITE_TOKEN', 'OTEL_EXPORTER_OTLP_ENDPOINT', *DEFAULTS.keys)))
      end

      def initialize(values)
        @host = values.fetch('SVC_HOST')
        @port = integer(values, 'SVC_PORT', 1, 65_535)
        @revision = text(values, 'SVC_REVISION', /\A[A-Za-z0-9._-]{1,64}\z/)
        @log_level = enum(values, 'SVC_LOG_LEVEL', LEVELS)
        @workers = integer(values, 'SVC_PUMA_WORKERS', 0, 64)
        @threads = integer(values, 'SVC_PUMA_THREADS', 1, 256)
        @drain_delay = integer(values, 'SVC_DRAIN_DELAY', 0, 120)
        @shutdown_timeout = integer(values, 'SVC_SHUTDOWN_TIMEOUT', 1, 300)
        @write_token = token(values)
        @otlp_endpoint = values['OTEL_EXPORTER_OTLP_ENDPOINT']
        raise ConfigError, 'SVC_HOST must not be empty' if @host.empty?
        raise ConfigError, 'SVC_DRAIN_DELAY must be smaller than SVC_SHUTDOWN_TIMEOUT' unless @drain_delay < @shutdown_timeout

        freeze
      end

      private

      def integer(values, name, low, high)
        raw = values.fetch(name)
        raise ConfigError, "#{name} must be an integer in #{low}..#{high}" unless /\A[0-9]{1,9}\z/.match?(raw)

        value = Integer(raw, 10)
        raise ConfigError, "#{name} must be an integer in #{low}..#{high}" unless (low..high).cover?(value)

        value
      end

      def text(values, name, pattern)
        raw = values.fetch(name)
        raise ConfigError, "#{name} has an invalid format" unless pattern.match?(raw)

        raw
      end

      def enum(values, name, allowed)
        raw = values.fetch(name)
        raise ConfigError, "#{name} must be one of #{allowed.join(', ')}" unless allowed.include?(raw)

        raw
      end

      def token(values)
        raw = values['SVC_WRITE_TOKEN']
        raise ConfigError, 'SVC_WRITE_TOKEN is required' if raw.nil?
        raise ConfigError, 'SVC_WRITE_TOKEN must be 16-256 printable characters' unless /\A[\x21-\x7e]{16,256}\z/.match?(raw)

        raw
      end
    end
  end
end
