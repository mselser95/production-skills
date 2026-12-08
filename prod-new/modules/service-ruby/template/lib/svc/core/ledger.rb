# frozen_string_literal: true

require_relative 'event'

module Svc
  module Core
    class Overdraft < StandardError; end

    # The journal holds an entry the rules refuse, so the state cannot be rebuilt. Only admitted events are ever journalled, so a refused
    # one is corruption, never something to skip. The message names the entry index and its id, never an amount.
    class CorruptJournal < StandardError; end

    # The units ledger: a balance that never goes negative and admits each event id once.
    # A value object: apply returns the next ledger, it never mutates this one.
    class Ledger
      attr_reader :balance

      def self.empty
        new(0, {})
      end

      # Rebuilds the ledger from the journal. Only admitted events are journalled and the admitted-id set is unbounded, so every entry must
      # apply: the first one that is not an Event, repeats an id, or that the rules refuse raises CorruptJournal. No partial ledger is returned.
      def self.recover(entries)
        raise CorruptJournal, 'journal is corrupt: it is not a list; refusing to serve a partial ledger' unless entries.is_a?(Array)

        # every earlier entry was admitted, so the entry's index is the number of ids admitted so far
        entries.reduce(empty) { |ledger, entry| fold(ledger, entry, ledger.admitted_count) }
      end

      def self.fold(ledger, entry, index)
        raise CorruptJournal, corruption(index, nil, 'is not an event') unless entry.is_a?(Event)
        raise CorruptJournal, corruption(index, entry.id, 'repeats an id already admitted') if ledger.admitted?(entry.id)

        admit(ledger, entry, index)
      end

      def self.admit(ledger, event, index)
        ledger.apply(event).first
      rescue Overdraft
        raise CorruptJournal, corruption(index, event.id, 'withdraws more than the balance holds')
      end

      def self.corruption(index, id, why)
        "journal is corrupt: entry #{index}#{" (id #{id})" if id} #{why}; refusing to serve a partial ledger"
      end
      private_class_method :fold, :admit, :corruption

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
