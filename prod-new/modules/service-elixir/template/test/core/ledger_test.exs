defmodule Service.Core.LedgerTest do
  use ExUnit.Case, async: true

  alias Service.Core.{Event, Ledger}

  defp dep(id, amount), do: %Event{id: id, kind: :deposit, amount: amount}
  defp wd(id, amount), do: %Event{id: id, kind: :withdraw, amount: amount}

  test "a deposit then a withdrawal moves the balance" do
    {:applied, l1} = Ledger.decide(Ledger.empty(), dep("a", 10), false)
    assert l1.balance == 10
    {:applied, l2} = Ledger.decide(l1, wd("b", 4), false)
    assert l2.balance == 6
  end

  test "an uncovered withdrawal is rejected and leaves the ledger alone" do
    {:applied, l1} = Ledger.decide(Ledger.empty(), dep("a", 5), false)
    assert {:rejected, ^l1} = Ledger.decide(l1, wd("b", 6), false)
  end

  test "a repeated id is a duplicate and changes nothing" do
    {:applied, l1} = Ledger.decide(Ledger.empty(), dep("a", 5), false)
    assert {:duplicate, ^l1} = Ledger.decide(l1, dep("a", 5), true)
  end

  test "an event needs a bounded non-empty id and a positive amount" do
    empty = Ledger.empty()
    assert {:invalid, ^empty} = Ledger.decide(empty, dep("", 1), false)
    assert {:invalid, ^empty} = Ledger.decide(empty, dep(String.duplicate("x", 65), 1), false)
    assert {:invalid, ^empty} = Ledger.decide(empty, dep("a", 0), false)
    assert {:invalid, ^empty} = Ledger.decide(empty, wd("a", -3), false)
    assert {:invalid, ^empty} = Ledger.decide(empty, %Event{id: "a", kind: :transfer, amount: 1}, false)
    assert {:applied, _next} = Ledger.decide(empty, dep(String.duplicate("x", 64), 1), false)
  end

  test "an invalid event is invalid even when its id was seen" do
    empty = Ledger.empty()
    assert {:invalid, ^empty} = Ledger.decide(empty, dep("a", 0), true)
  end

  test "a deposit that would pass the signed 64-bit range is rejected" do
    max = Ledger.max_balance()
    {:applied, full} = Ledger.decide(Ledger.empty(), dep("a", max), false)
    assert full.balance == max
    assert {:rejected, ^full} = Ledger.decide(full, dep("b", 1), false)
    empty = Ledger.empty()
    assert {:rejected, ^empty} = Ledger.decide(empty, dep("c", max + 1), false)
  end
end
