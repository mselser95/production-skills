defmodule Service.Shell.Server do
  @moduledoc """
  The composition root: metrics, readiness, the journal, the ledger writer and the HTTP listener, in that start order
  (so the listener stops first). `/readyz` is 200 only once the writer finished recovery (`Service.Shell.Recovery`). Every process has a name derived from the `:prefix` option, so several servers can run
  in one VM (the tests do). Draining flips readiness BEFORE anything stops; the listener then finishes the requests
  in flight (`shutdown_timeout`) and refuses new connections.

  Supervision: top level `:one_for_one` over metrics, readiness, the data supervisor and the listener; the data supervisor
  is `:rest_for_one` over the store then the writer (see `init/1`). FAIL FAST: a journal that cannot be folded crashes the
  writer on every start and, after the restart intensity is exhausted, stops the application instead of serving an empty
  ledger.
  """

  use Supervisor

  alias Service.Orchestration.LedgerServer
  alias Service.Shell.{Config, Lifecycle, MemoryStore, Metrics, Observability, Recovery, Router}

  @doc """
  Options: `:prefix` (an atom naming the processes), `:logs` (an IO device, default `:stdio`), `:store`
  (`{module, ref}` replacing the in-memory journal).
  """
  def child_spec([%Config{} = config, opts]) do
    %{id: __MODULE__, start: {__MODULE__, :start_link, [config, opts]}, type: :supervisor}
  end

  @spec start_link(Config.t(), keyword()) :: Supervisor.on_start()
  def start_link(%Config{} = config, opts \\ []), do: Supervisor.start_link(__MODULE__, {config, opts})

  @impl true
  def init({config, opts}) do
    prefix = Keyword.get(opts, :prefix, __MODULE__)
    name = fn part -> Module.concat(prefix, part) end

    ctx = %{
      ledger: name.(Ledger),
      metrics: name.(Metrics),
      lifecycle: name.(Lifecycle),
      recovery: name.(Recovery),
      logs: Keyword.get(opts, :logs, :stdio),
      call_timeout: config.call_timeout_millis
    }

    store = Keyword.get(opts, :store, {MemoryStore, name.(MemoryStore)})

    data = [
      child(:store, {MemoryStore, name: name.(MemoryStore)}),
      child(:recovery, {Recovery, name: ctx.recovery}),
      child(
        :ledger,
        {LedgerServer,
         name: ctx.ledger,
         store: store,
         telemetry: {Observability, ctx.metrics},
         readiness: {Recovery, ctx.recovery},
         idempotency_window: config.idempotency_window}
      )
    ]

    children = [
      child(:metrics, {Metrics, name: ctx.metrics, revision: config.revision}),
      child(:lifecycle, {Lifecycle, name: ctx.lifecycle}),
      # the journal and its writer are one failure domain, supervised together and apart from everything else
      %{id: :data, type: :supervisor, start: {Supervisor, :start_link, [data, [strategy: :rest_for_one]]}},
      Supervisor.child_spec(
        {Bandit,
         plug: {Router, ctx},
         scheme: :http,
         ip: config.host,
         port: config.port,
         startup_log: false,
         thousand_island_options: [shutdown_timeout: config.shutdown_millis]},
        id: :bandit
      )
    ]

    # Top level one_for_one: a crashed metrics or readiness agent, or the listener, restarts alone and never touches the
    # journal. The nested supervisor is rest_for_one over [store, writer]: a crashed store restarts the writer behind it,
    # a crashed writer leaves the store (and its journal) alone and rebuilds itself from it when it starts.
    # Fail fast: a journal the writer cannot fold crashes it on every start; the nested supervisor gives up after 3
    # restarts in 5 s, the top one after 3 more, and the application stops. The operator sees a repeated
    # "GenServer ... terminating" report from the writer, then the application stopping, and the VM exiting (a release
    # exits non-zero): the service never answers requests from an empty ledger.
    Supervisor.init(children, strategy: :one_for_one)
  end

  @doc "The port the listener is bound to (the real one when the configured port is 0)."
  @spec port(Supervisor.supervisor()) :: :inet.port_number()
  def port(supervisor) do
    {_id, listener, _type, _modules} = supervisor |> Supervisor.which_children() |> List.keyfind!(:bandit, 0)
    {:ok, {_ip, port}} = ThousandIsland.listener_info(listener)
    port
  end

  @doc "Readiness drops first: a load balancer stops sending before the listener stops."
  @spec drain(Config.t(), Supervisor.supervisor(), keyword()) :: :ok
  def drain(%Config{drain_millis: millis}, supervisor, opts \\ []) do
    {_id, lifecycle, _type, _modules} = supervisor |> Supervisor.which_children() |> List.keyfind!(:lifecycle, 0)
    :ok = Lifecycle.drain(lifecycle)
    Process.sleep(Keyword.get(opts, :drain_millis, millis))
  end

  defp child(id, spec), do: Supervisor.child_spec(spec, id: id)
end
