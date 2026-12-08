defmodule Service.Shell.Observability do
  @moduledoc """
  Binds the orchestration's `Telemetry` port: counters and the balance go to `Service.Shell.Metrics`, spans are
  `:telemetry` events `[:service, :span, :start | :stop | :exception]` carrying the span name. Exporting them
  (an OpenTelemetry bridge) is a decision of the integrator and is not shipped here.
  """

  @behaviour Service.Orchestration.Telemetry

  alias Service.Shell.Metrics

  @impl true
  def span(_metrics, name, meta, body), do: traced(name, meta, body)

  @doc "A span with extra metadata (the HTTP shell adds the trace ids)."
  @spec traced(String.t(), map(), (-> result)) :: result when result: var
  def traced(name, meta, body) do
    meta = Map.put(meta, :name, name)
    :telemetry.span([:service, :span], meta, fn -> {body.(), meta} end)
  end

  @impl true
  def command(metrics, command, outcome), do: Metrics.command(metrics, command, outcome)

  @impl true
  def command_failed(metrics, command), do: Metrics.command(metrics, command, :failed)

  @impl true
  def balance(metrics, minor_units), do: Metrics.balance(metrics, minor_units)
end
