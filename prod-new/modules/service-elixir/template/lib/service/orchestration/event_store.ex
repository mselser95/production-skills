defmodule Service.Orchestration.EventStore do
  @moduledoc """
  Port: the journal. An `append/2` that returns `:ok` is durable as far as this port promises. An `{:error, _}` or an
  exception means the event was NOT journaled and the ledger must not advance.
  """

  alias Service.Core.Event

  @callback append(ref :: term(), Event.t()) :: :ok | {:error, term()}

  @doc """
  Every journaled event, oldest first. The writer folds it when it (re)starts, so a restart rebuilds the balance and the
  idempotency window from the journal instead of beginning empty. A store that cannot return its whole journal in
  bounded time must return what recovery needs (at least the last window of applied ids and a balance snapshot).
  """
  @callback events(ref :: term()) :: [Event.t()]
end
