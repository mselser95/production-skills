defmodule Service.Fakes do
  @moduledoc "Test doubles for the orchestration ports: every call is sent to the pid given as the reference."

  defmodule Telemetry do
    @behaviour Service.Orchestration.Telemetry

    @impl true
    def span(pid, name, body) do
      send(pid, {:span, name})
      body.()
    end

    @impl true
    def command(pid, command, outcome), do: send(pid, {:command, command, outcome}) && :ok

    @impl true
    def command_failed(pid, command), do: send(pid, {:command_failed, command}) && :ok

    @impl true
    def balance(pid, units), do: send(pid, {:balance, units}) && :ok
  end

  defmodule BrokenTelemetry do
    @moduledoc "Counters that raise: the writer must neither crash nor hide the journal's own failure."
    @behaviour Service.Orchestration.Telemetry

    @impl true
    def span(_pid, _name, body), do: body.()

    @impl true
    def command(_pid, _command, _outcome), do: raise("counter down")

    @impl true
    def command_failed(_pid, _command), do: raise("counter down")

    @impl true
    def balance(_pid, _units), do: raise("gauge down")
  end

  defmodule Store do
    @behaviour Service.Orchestration.EventStore

    @impl true
    def append(pid, event), do: send(pid, {:append, event}) && :ok
  end

  defmodule FailingStore do
    @behaviour Service.Orchestration.EventStore

    @impl true
    def append(_pid, _event), do: {:error, :disk_full}
  end

  defmodule RaisingStore do
    @behaviour Service.Orchestration.EventStore

    @impl true
    def append(_pid, _event), do: raise("journal exploded")
  end
end
