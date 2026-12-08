defmodule Service.Core.LedgerPropertiesTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Service.Core.{Event, Ledger}

  defp events do
    gen all(
          id <- member_of(["a", "b", "c", "d", "e"]),
          kind <- member_of([:deposit, :withdraw]),
          amount <- integer(-2..1000)
        ) do
      %Event{id: id, kind: kind, amount: amount}
    end
  end

  # the reference run: a seen-set that never forgets, the applied events in order
  defp run(events) do
    Enum.reduce(events, {Ledger.empty(), MapSet.new(), []}, fn event, {ledger, seen, applied} ->
      case Ledger.decide(ledger, event, MapSet.member?(seen, event.id)) do
        {:applied, next} -> {next, MapSet.put(seen, event.id), [event | applied]}
        {_other, _same} -> {ledger, seen, applied}
      end
    end)
  end

  property "any sequence conserves the sum of the applied events and never goes negative" do
    check all(events <- list_of(events(), max_length: 60)) do
      {ledger, _seen, applied} = run(events)

      expected =
        Enum.reduce(applied, 0, fn e, acc -> if e.kind == :deposit, do: acc + e.amount, else: acc - e.amount end)

      assert ledger.balance == expected
      assert ledger.balance >= 0
    end
  end

  property "re-applying an admitted event changes nothing" do
    check all(events <- list_of(events(), max_length: 60), replay <- events()) do
      {ledger, seen, applied} = run(events)

      # an invalid event is :invalid whether or not its id was seen: only a valid replay is a duplicate
      if Event.valid?(replay) and Enum.any?(applied, &(&1.id == replay.id)) do
        assert {:duplicate, ^ledger} = Ledger.decide(ledger, replay, MapSet.member?(seen, replay.id))
      end
    end
  end

  property "replaying the applied log rebuilds the same state" do
    check all(events <- list_of(events(), max_length: 60)) do
      {ledger, _seen, applied} = run(events)
      {rebuilt, _seen, reapplied} = applied |> Enum.reverse() |> run()
      assert rebuilt == ledger
      assert length(reapplied) == length(applied)
    end
  end
end
