# frozen_string_literal: true

# verifies: units_ledger/conservation
# verifies: units_ledger/idempotency
# verifies: units_ledger/recovery_rebuild_from_log

require 'test_helper'

class TestLedgerProperties < Minitest::Test
  G = PropCheck::Generators
  L = Svc::Core::Ledger

  def commands
    G.array(G.tuple(G.choose(0..9), G.one_of(G.constant(:deposit), G.constant(:withdraw)), G.choose(1..500)), max: 40)
  end

  # Drives the ledger like the service does and returns [admitted events, final ledger, expected balance].
  def run_all(cmds)
    ledger = L.empty
    log = []
    expected = 0
    cmds.each do |n, kind, amount|
      event = Svc::Core::Event.new(id: "e#{n}", kind: kind, amount: amount)
      begin
        next_ledger, outcome = ledger.apply(event)
      rescue Svc::Core::Overdraft
        next
      end
      next unless outcome == :applied

      log << event
      ledger = next_ledger
      expected += kind == :deposit ? amount : -amount
    end
    [log, ledger, expected]
  end

  def test_any_sequence_conserves_and_never_goes_negative
    PropCheck.forall(commands) do |cmds|
      _log, ledger, expected = run_all(cmds)

      assert_equal expected, ledger.balance
      assert_operator ledger.balance, :>=, 0
    end
  end

  def test_reapplying_an_admitted_event_changes_nothing
    PropCheck.forall(commands) do |cmds|
      log, ledger, = run_all(cmds)
      log.each do |event|
        again, outcome = ledger.apply(event)

        assert_equal :duplicate, outcome
        assert_same ledger, again
      end
    end
  end

  def test_replaying_the_admitted_log_rebuilds_the_state
    PropCheck.forall(commands) do |cmds|
      log, ledger, = run_all(cmds)
      rebuilt = L.recover(log)

      assert_equal ledger.balance, rebuilt.balance
      assert_equal ledger.admitted_count, rebuilt.admitted_count
    end
  end
end
