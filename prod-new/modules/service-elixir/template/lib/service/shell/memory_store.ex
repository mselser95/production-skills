defmodule Service.Shell.MemoryStore do
  @moduledoc """
  The default journal, an in-memory STAND-IN: events kept in one process for its lifetime. It is unbounded (every applied
  event stays until the process ends, so memory grows with the event count) and it is lost when the process crashes or
  the VM stops, so after a store crash the writer correctly rebuilds an EMPTY ledger. It exists so the template runs and
  the recovery path is exercised. A real store must: make `append/2` durable before it returns `:ok`; return its events in
  append order from `events/1`; and keep recovery bounded (a snapshot of the balance plus at least the last
  idempotency-window of applied ids, instead of the whole history). See production.yaml, durability.
  """

  @behaviour Service.Orchestration.EventStore

  use Agent

  @spec start_link(keyword()) :: Agent.on_start()
  def start_link(opts), do: Agent.start_link(fn -> [] end, Keyword.take(opts, [:name]))

  @impl true
  def append(agent, event), do: Agent.update(agent, &[event | &1])

  @impl true
  def events(agent), do: agent |> Agent.get(& &1) |> Enum.reverse()
end
