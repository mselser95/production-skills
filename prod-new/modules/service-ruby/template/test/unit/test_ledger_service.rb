# frozen_string_literal: true

# verifies: units_ledger/journal_before_state
# verifies: units_ledger/single_writer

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
end
