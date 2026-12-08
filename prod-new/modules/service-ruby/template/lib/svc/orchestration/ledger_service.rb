# frozen_string_literal: true

require_relative '../core/amount'
require_relative '../core/event'
require_relative '../core/ledger'

module Svc
  module Orchestration
    # The single writer. Journal first, then state: a failing journal leaves the state untouched.
    # A journal the rules refuse raises Core::CorruptJournal from the constructor: no service exists over a partial ledger.
    # Ports (duck-typed, declared in sig/svc.rbs): journal#append(event), journal#events,
    # recorder#count(command, outcome), recorder#balance(minor), recorder#span(name, attrs) { }.
    class LedgerService
      SPANS = { deposit: 'svc.deposit', withdraw: 'svc.withdraw' }.freeze

      def initialize(journal:, recorder:)
        @journal = journal
        @recorder = recorder
        @lock = Mutex.new
        @ledger = Core::Ledger.recover(journal.events)
        @recorder.balance(@ledger.balance)
      end

      def balance
        @lock.synchronize { @ledger.balance }
      end

      def deposit(id, amount_text)
        command(:deposit, id, amount_text)
      end

      def withdraw(id, amount_text)
        command(:withdraw, id, amount_text)
      end

      private

      def command(kind, id, amount_text)
        @recorder.span(SPANS.fetch(kind), { 'event_type' => kind.to_s }) do
          outcome = run(kind, id, amount_text)
          @recorder.count(kind.to_s, outcome.to_s)
          [outcome, balance]
        end
      end

      def run(kind, id, amount_text)
        event = Core::Event.new(id: id, kind: kind, amount: Core::Amount.parse(amount_text))
        @lock.synchronize { admit(event) }
      rescue Core::InvalidAmount, Core::InvalidEvent
        :invalid
      rescue Core::Overdraft
        :rejected
      end

      def admit(event)
        next_ledger, outcome = @ledger.apply(event)
        return outcome if outcome == :duplicate

        @journal.append(event)
        @ledger = next_ledger
        @recorder.balance(next_ledger.balance)
        outcome
      end
    end
  end
end
