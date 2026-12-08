defmodule Service.Orchestration.Readiness do
  @moduledoc """
  Port: whether the writer has rebuilt its state from the journal. The writer signals `false` the moment it starts (and
  again whenever a recovery begins or fails) and `true` only once the whole journal is folded and the balance published;
  the shell binds it to what `/readyz` reads. Optional: a writer started without it signals nothing.
  """

  @callback recovered(ref :: term(), recovered :: boolean()) :: :ok
end
