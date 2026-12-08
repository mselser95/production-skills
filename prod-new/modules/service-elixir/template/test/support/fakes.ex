defmodule Service.Fakes do
  @moduledoc "Test doubles for the orchestration ports: every call is sent to the pid given as the reference."

  defmodule Telemetry do
    @behaviour Service.Orchestration.Telemetry

    @impl true
    def span(pid, name, _meta, body) do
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

  defmodule ListStore do
    @moduledoc "A journal in an Agent: the reference is the Agent's name. Survives a writer crash, not its own."
    @behaviour Service.Orchestration.EventStore

    def start_link(name), do: Agent.start_link(fn -> [] end, name: name)

    @impl true
    def append(name, event), do: Agent.update(name, &[event | &1])

    @impl true
    def events(name), do: name |> Agent.get(& &1) |> Enum.reverse()
  end

  defmodule CorruptStore do
    @moduledoc "A journal holding something that is not an event: recovery cannot fold it."
    @behaviour Service.Orchestration.EventStore

    @impl true
    def append(_ref, _event), do: :ok

    @impl true
    def events(_ref), do: [%{bogus: true}]
  end

  defmodule BrokenTelemetry do
    @moduledoc "Counters that raise: the writer must neither crash nor hide the journal's own failure."
    @behaviour Service.Orchestration.Telemetry

    @impl true
    def span(_pid, _name, _meta, body), do: body.()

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

    @impl true
    def events(_pid), do: []
  end

  defmodule FailingStore do
    @behaviour Service.Orchestration.EventStore

    @impl true
    def append(_pid, _event), do: {:error, :disk_full}

    @impl true
    def events(_pid), do: []
  end

  defmodule RaisingStore do
    @behaviour Service.Orchestration.EventStore

    @impl true
    def append(_pid, _event), do: raise("journal exploded")

    @impl true
    def events(_pid), do: []
  end

  defmodule FixedStore do
    @moduledoc "A journal that is its own reference: `events/1` returns the list it was given, `append/2` journals nothing."
    @behaviour Service.Orchestration.EventStore

    @impl true
    def append(_journal, _event), do: :ok

    @impl true
    def events(journal), do: journal
  end

  defmodule GatedStore do
    @moduledoc "A journal whose `events/1` tells the test it was asked and waits for `:release` before answering."
    @behaviour Service.Orchestration.EventStore

    @impl true
    def append(_pid, _event), do: :ok

    @impl true
    def events(pid) do
      send(pid, {:recovering, self()})

      receive do
        :release -> []
      after
        10_000 -> []
      end
    end
  end

  defmodule Readiness do
    @moduledoc "The readiness port: every signal is sent to the pid given as the reference."
    @behaviour Service.Orchestration.Readiness

    @impl true
    def recovered(pid, state), do: send(pid, {:recovered, state}) && :ok
  end
end
