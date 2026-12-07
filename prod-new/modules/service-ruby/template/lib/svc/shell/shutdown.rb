# frozen_string_literal: true

module Svc
  module Shell
    # Graceful stop: on the signal, flip readiness FIRST (so a load balancer stops sending), wait
    # the drain delay, then hand over to the handler that was installed before us (Puma's own,
    # which stops accepting and lets in-flight requests finish within force_shutdown_after).
    # The trap body only starts a thread: a Mutex cannot be taken inside a trap handler.
    module Shutdown
      def self.install(lifecycle:, log:, delay:, signal: 'TERM', sleeper: Kernel.method(:sleep))
        # @type var previous: untyped
        previous = nil
        replaced = Signal.trap(signal) do
          Thread.new do
            lifecycle.drain!
            log.info('draining', signal: signal, delay_seconds: delay)
            sleeper.call(delay) if delay.positive?
            previous.call if previous.respond_to?(:call)
          end
        end
        previous = replaced
      end
    end
  end
end
