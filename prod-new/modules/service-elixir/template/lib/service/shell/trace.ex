defmodule Service.Shell.Trace do
  @moduledoc """
  W3C trace context (the `traceparent` header). An incoming valid header is continued: same trace id, a fresh span id
  whose parent is the caller's span. A missing or malformed header starts a new trace. Nothing is exported from here:
  the ids ride on telemetry metadata, in logs and in the response header.
  """

  @pattern ~r/\A00-([0-9a-f]{32})-([0-9a-f]{16})-([0-9a-f]{2})\z/

  @enforce_keys [:trace_id, :span_id, :flags]
  defstruct [:trace_id, :span_id, :parent_id, :flags]

  @type t :: %__MODULE__{trace_id: String.t(), span_id: String.t(), parent_id: String.t() | nil, flags: String.t()}

  @spec from_header(String.t() | nil) :: t()
  def from_header(header) when is_binary(header) do
    case Regex.run(@pattern, header) do
      [_all, trace_id, parent_id, flags] -> continue(trace_id, parent_id, flags)
      nil -> fresh()
    end
  end

  def from_header(_missing), do: fresh()

  @spec to_header(t()) :: String.t()
  def to_header(%__MODULE__{trace_id: t, span_id: s, flags: f}), do: "00-#{t}-#{s}-#{f}"

  defp continue(trace_id, parent_id, flags) do
    if all_zero?(trace_id) or all_zero?(parent_id) do
      fresh()
    else
      %__MODULE__{trace_id: trace_id, span_id: random_hex(8), parent_id: parent_id, flags: flags}
    end
  end

  defp fresh, do: %__MODULE__{trace_id: random_hex(16), span_id: random_hex(8), parent_id: nil, flags: "01"}

  defp all_zero?(hex), do: String.replace(hex, "0", "") == ""

  defp random_hex(bytes), do: bytes |> :crypto.strong_rand_bytes() |> Base.encode16(case: :lower)
end
