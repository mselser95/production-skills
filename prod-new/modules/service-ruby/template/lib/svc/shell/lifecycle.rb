# frozen_string_literal: true

module Svc
  module Shell
    # Readiness state: ready until a drain starts; /readyz reads it, shutdown flips it first.
    class Lifecycle
      def initialize
        @lock = Mutex.new
        @draining = false
      end

      def draining?
        @lock.synchronize { @draining }
      end

      def drain!
        @lock.synchronize { @draining = true }
      end
    end
  end
end
