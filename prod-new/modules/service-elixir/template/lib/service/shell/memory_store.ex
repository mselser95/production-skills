defmodule Service.Shell.MemoryStore do
  @moduledoc "The default journal: events kept in the process for its lifetime (see production.yaml, durability)."

  @behaviour Service.Orchestration.EventStore

  use Agent

  @spec start_link(keyword()) :: Agent.on_start()
  def start_link(opts), do: Agent.start_link(fn -> [] end, Keyword.take(opts, [:name]))

  @impl true
  def append(agent, event), do: Agent.update(agent, &[event | &1])

  @spec events(Agent.agent()) :: [Service.Core.Event.t()]
  def events(agent), do: agent |> Agent.get(& &1) |> Enum.reverse()
end
