# frozen_string_literal: true

module Svc
  module Shell
    # The journal port, in memory: process lifetime only (production.yaml says so). A durable
    # journal replaces this class behind the same two methods; append must raise on failure.
    class MemoryJournal
      def initialize
        @events = []
        @lock = Mutex.new
      end

      def append(event)
        @lock.synchronize { @events << event }
        nil
      end

      def events
        @lock.synchronize { @events.dup }
      end
    end
  end
end
