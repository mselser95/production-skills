# frozen_string_literal: true

# verifies: units_ledger/no_overdraft
# verifies: units_ledger/recovery_rebuild_from_log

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

  def corrupt_journals
    {
      'a withdrawal the balance cannot cover' => [[event('a', :deposit, 5), event('w', :withdraw, 9191)], 'entry 1 (id w)', %w[9191]],
      'a duplicate id' => [[event('a', :deposit, 5), event('a', :deposit, 3131)], 'entry 1 (id a)', %w[3131]],
      'a duplicate after applied entries' => [%w[a b c b].each_with_index.map { |id, i| event(id, :deposit, i == 3 ? 4242 : 5) }, 'entry 3 (id b)', %w[4242]],
      'nil' => [[event('a', :deposit, 5), nil], 'entry 1 ', []],
      'a hash shaped like an event' => [[{ id: 'x', kind: :deposit, amount: 6262 }], 'entry 0 ', %w[6262]],
      'a string' => [['not-an-event'], 'entry 0 ', ['not-an-event']],
      'an object with the right readers' => [[Struct.new(:id, :kind, :amount).new('z', :deposit, 7373)], 'entry 0 ', %w[7373]]
    }
  end

  def test_a_journal_entry_the_rules_refuse_fails_recovery_naming_the_entry_and_never_an_amount
    corrupt_journals.each do |why, (entries, named, never)|
      error = assert_raises(Svc::Core::CorruptJournal, why) { L.recover(entries) }
      assert_includes error.message, named, why
      assert_includes error.message, 'refusing to serve a partial ledger', why
      never.each { |secret| refute_includes error.message, secret, why }
    end
  end

  def test_a_journal_that_is_not_a_list_fails_recovery_too
    [nil, 'x', { a: 1 }].each { |bad| assert_raises(Svc::Core::CorruptJournal) { L.recover(bad) } }
  end

  def test_recovery_over_an_admitted_journal_rebuilds_the_balance_and_the_ids
    ledger = L.recover([event('a', :deposit, 70), event('b', :withdraw, 20), event('c', :withdraw, 50)])

    assert_equal 0, ledger.balance
    assert_equal 3, ledger.admitted_count
    assert ledger.admitted?('a')
    refute ledger.admitted?('d')
    assert_equal 0, L.recover([]).balance
  end
end
