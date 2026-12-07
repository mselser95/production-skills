# frozen_string_literal: true

# verifies: units_ledger/no_overdraft

require 'test_helper'

class TestLedger < Minitest::Test
  L = Svc::Core::Ledger
  E = Svc::Core::Event

  def event(id, kind, amount)
    E.new(id: id, kind: kind, amount: amount)
  end

  def test_an_uncovered_withdrawal_raises_and_leaves_the_state_alone
    ledger, = L.empty.apply(event('a', :deposit, 100))
    assert_raises(Svc::Core::Overdraft) { ledger.apply(event('b', :withdraw, 101)) }
    assert_equal 100, ledger.balance
    refute ledger.admitted?('b')
  end

  def test_an_event_needs_a_bounded_non_empty_id
    ['', 'a b', 'x' * 65, nil, 'é'].each { |bad| assert_raises(Svc::Core::InvalidEvent) { event(bad, :deposit, 1) } }
    assert_raises(Svc::Core::InvalidEvent) { event('a', :refund, 1) }
    assert_raises(Svc::Core::InvalidEvent) { event('a', :deposit, 0) }
    assert_raises(Svc::Core::InvalidEvent) { event('a', :deposit, 1.5) }
  end

  def test_the_ledger_is_a_frozen_value
    ledger = L.empty

    assert_predicate ledger, :frozen?
    refute_same ledger, ledger.apply(event('a', :deposit, 1)).first
    assert_equal 0, ledger.balance
    assert_equal 0, ledger.admitted_count
  end

  def test_a_withdrawal_of_the_whole_balance_is_allowed
    ledger, = L.empty.apply(event('a', :deposit, 5))

    assert_equal 0, ledger.apply(event('b', :withdraw, 5)).first.balance
  end
end
