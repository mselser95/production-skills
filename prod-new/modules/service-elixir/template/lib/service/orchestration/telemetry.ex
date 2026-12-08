defmodule Service.Orchestration.Telemetry do
  @moduledoc """
  Port: tracing and metrics as the orchestration needs them; the shell binds it to a real backend.
  """

  alias Service.Core.Ledger

  @doc """
  Runs the body inside a span of that name. `meta` is the trace context the caller passed to the writer
  (`%{trace_id: ..., parent_id: ...}`, or `%{}`), merged into the span's metadata so the span belongs to the request's trace.
  """
  @callback span(ref :: term(), name :: String.t(), meta :: map(), body :: (-> result)) :: result when result: var

  @doc "Counts one command by its kind (deposit, withdraw) and outcome."
  @callback command(ref :: term(), command :: String.t(), outcome :: Ledger.outcome()) :: :ok

  @doc "Counts one command whose journal append failed: nothing was applied, the state is unchanged."
  @callback command_failed(ref :: term(), command :: String.t()) :: :ok

  @doc "Publishes the balance after the last applied command."
  @callback balance(ref :: term(), minor_units :: non_neg_integer()) :: :ok
end
