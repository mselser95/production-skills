# frozen_string_literal: true

# Puma reads its settings from the validated Config, never from ENV directly.
require_relative '../lib/svc/shell/boot'

built = Svc::Shell::Boot.built
config = built.config

bind "tcp://#{config.host}:#{config.port}"
workers config.workers
threads config.threads, config.threads
environment 'production'
rackup File.expand_path('../config.ru', __dir__)
preload_app!
quiet
log_requests false
first_data_timeout 30
persistent_timeout 20
force_shutdown_after config.shutdown_timeout

on_booted do
  Svc::Shell::Shutdown.install(lifecycle: built.lifecycle, log: built.log, delay: config.drain_delay)
  built.log.info('listening', host: config.host, port: config.port, revision: config.revision, workers: config.workers, threads: config.threads)
end

on_stopped do
  Svc::Shell::Tracing.shutdown
  built.log.info('stopped')
end
