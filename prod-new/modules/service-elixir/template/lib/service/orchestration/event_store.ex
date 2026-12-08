defmodule Service.Orchestration.EventStore do
  @moduledoc """
  Port: the journal. An `append/2` that returns `:ok` is durable as far as this port promises. An `{:error, _}` or an
  exception means the event was NOT journaled and the ledger must not advance.
  """

  alias Service.Core.Event

  @callback append(ref :: term(), Event.t()) :: :ok | {:error, term()}
end
