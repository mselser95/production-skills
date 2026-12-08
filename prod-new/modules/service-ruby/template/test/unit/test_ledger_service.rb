# frozen_string_literal: true

# verifies: units_ledger/journal_before_state
# verifies: units_ledger/single_writer
# verifies: units_ledger/recovery_rebuild_from_log

require 'test_helper'

class TestLedgerService < Minitest::Test
  class Recorder
    attr_reader :counts, :balances, :spans

    def initialize
      @counts = []
      @balances = []
      @spans = []
    end

    def count(command, outcome) = @counts << [command, outcome]
    def balance(minor) = @balances << minor

    def span(name, attributes)
      @spans << [name, attributes]
      yield
    end
  end

  class FailingJournal < Svc::Shell::MemoryJournal
    def append(_event) = raise(IOError, 'disk full')
  end

  def service(journal = Svc::Shell::MemoryJournal.new)
    rec = Recorder.new
    [Svc::Orchestration::LedgerService.new(journal: journal, recorder: rec), rec, journal]
  end

  def test_a_failing_journal_leaves_the_state_unchanged
    svc, = service(FailingJournal.new)
    assert_raises(IOError) { svc.deposit('a', '1.00') }
    assert_equal 0, svc.balance
  end

  def test_commands_report_outcomes_and_spans
    svc, rec, journal = service

    assert_equal [:applied, 500], svc.deposit('a', '5.00')
    assert_equal [:duplicate, 500], svc.deposit('a', '5.00')
    assert_equal [:rejected, 500], svc.withdraw('b', '9.00')
    assert_equal [:invalid, 500], svc.withdraw('c', 'abc')
    assert_equal [:invalid, 500], svc.deposit('bad id', '1.00')
    assert_equal %w[applied duplicate rejected invalid invalid], rec.counts.map(&:last)
    assert_equal ['svc.deposit', 'svc.withdraw'], rec.spans.map(&:first).uniq
    assert_equal 1, journal.events.length
  end

  def test_rebuilds_its_state_from_the_log_on_construction
    journal = Svc::Shell::MemoryJournal.new
    first, = service(journal)
    first.deposit('a', '2.50')
    second, rec, = service(journal)

    assert_equal 250, second.balance
    assert_equal [250], rec.balances
  end

  def test_concurrent_writers_never_lose_an_event
    svc, = service
    Sandbox.parallel_map(Array.new(8) { |t| t }, 8) { |t| 25.times { |i| svc.deposit("t#{t}-#{i}", '0.01') } }

    assert_equal 200, svc.balance
  end

  def test_a_new_service_over_the_same_journal_has_its_balance_and_treats_earlier_ids_as_duplicates
    journal = Svc::Shell::MemoryJournal.new
    first, = service(journal)
    first.deposit('a', '0.70')
    first.withdraw('b', '0.20')
    second, = service(journal)

    assert_equal 50, second.balance
    assert_equal [:duplicate, 50], second.deposit('a', '0.70')
    assert_equal [:duplicate, 50], second.withdraw('b', '0.20')
    assert_equal 2, journal.events.length
    assert_equal [:applied, 55], second.deposit('c', '0.05')
    assert_equal 55, service(journal).first.balance
  end

  class WatchingJournal
    attr_reader :seen
    attr_writer :recorder

    def initialize
      @events = []
      @seen = []
    end

    def events = @events.dup

    def append(event)
      @seen << @recorder.balances.last
      @events << event
      nil
    end
  end

  def test_the_journal_is_appended_before_the_state_advances
    journal = WatchingJournal.new
    svc, rec, = service(journal)
    journal.recorder = rec
    svc.deposit('a', '0.10')

    assert_equal [0], journal.seen, 'the append ran while the published balance was still the old one'
    assert_equal [0, 10], rec.balances
    assert_equal 10, svc.balance
  end

  class ListJournal
    def initialize(entries) = @entries = entries
    def events = @entries
    def append(_event) = raise(IOError, 'a recovery must not append')
  end

  def test_a_corrupt_journal_fails_construction_and_no_partial_ledger_is_served
    dep = ->(id, amount) { Svc::Core::Event.new(id: id, kind: :deposit, amount: amount) }
    {
      'a withdrawal the balance cannot cover' => [[dep.call('a', 5), Svc::Core::Event.new(id: 'w', kind: :withdraw, amount: 9191)], 'entry 1 (id w)'],
      'a duplicate id' => [[dep.call('a', 5), dep.call('a', 3131)], 'entry 1 (id a)'],
      'nil' => [[dep.call('a', 5), nil], 'entry 1 '],
      'a wrong type' => [['x'], 'entry 0 ']
    }.each do |why, (entries, named)|
      rec = Recorder.new
      error = assert_raises(Svc::Core::CorruptJournal, why) { Svc::Orchestration::LedgerService.new(journal: ListJournal.new(entries), recorder: rec) }
      assert_includes error.message, named, why
      refute_match(/9191|3131/, error.message, why)
      assert_empty rec.balances, "#{why}: a failed recovery publishes no balance"
    end
  end
end
