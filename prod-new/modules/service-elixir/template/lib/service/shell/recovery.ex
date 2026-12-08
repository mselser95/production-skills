defmodule Service.Shell.Recovery do
  @moduledoc """
  Readiness, second half: whether the writer has rebuilt its state from the journal. False from the start, true only once
  the writer's fold finished, false again while a `recover/2` runs and after a recovery that failed. It lives in the data
  supervisor, between the store and the writer: a restarted writer signals it again, a restarted store restarts both, and
  a crash of the metrics or the drain flag never changes it. `/readyz` answers 200 only when this AND the drain flag
  (`Service.Shell.Lifecycle`) say so; the writer's own mailbox is untouched, so a request that arrives during recovery
  still waits there (or is shed with 503 when the call times out).
  """

  use Agent

  @behaviour Service.Orchestration.Readiness

  @spec start_link(keyword()) :: Agent.on_start()
  def start_link(opts), do: Agent.start_link(fn -> false end, Keyword.take(opts, [:name]))

  @spec recovered?(Agent.agent()) :: boolean()
  def recovered?(agent), do: Agent.get(agent, & &1)

  @impl true
  def recovered(agent, recovered) when is_boolean(recovered), do: Agent.update(agent, fn _old -> recovered end)
end
