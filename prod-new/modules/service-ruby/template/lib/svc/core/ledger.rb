# frozen_string_literal: true

require_relative 'event'

module Svc
  module Core
    class Overdraft < StandardError; end

    # The units ledger: a balance that never goes negative and admits each event id once.
    # A value object: apply returns the next ledger, it never mutates this one.
    class Ledger
      attr_reader :balance

      def self.empty
        new(0, {})
      end

      def self.replay(events)
        events.reduce(empty) { |ledger, event| ledger.apply(event).first }
      end

      def initialize(balance, seen)
        @balance = balance
        @seen = seen.freeze
        freeze
      end

      def admitted?(id)
        @seen.key?(id)
      end

      def admitted_count
        @seen.size
      end

      # Returns [next_ledger, :applied | :duplicate]. Raises Overdraft and changes nothing.
      def apply(event)
        return [self, :duplicate] if admitted?(event.id)

        next_balance = event.kind == :deposit ? @balance + event.amount : @balance - event.amount
        raise Overdraft, 'withdrawal exceeds the balance' if next_balance.negative?

        [Ledger.new(next_balance, @seen.merge(event.id => true)), :applied]
      end
    end
  end
end
