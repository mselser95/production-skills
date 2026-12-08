defmodule Service.Shell.Lifecycle do
  @moduledoc "Readiness: true while serving, false from the moment draining starts (liveness is unaffected)."

  use Agent

  @spec start_link(keyword()) :: Agent.on_start()
  def start_link(opts), do: Agent.start_link(fn -> true end, Keyword.take(opts, [:name]))

  @spec ready?(Agent.agent()) :: boolean()
  def ready?(agent), do: Agent.get(agent, & &1)

  @spec drain(Agent.agent()) :: :ok
  def drain(agent), do: Agent.update(agent, fn _ready -> false end)
end
