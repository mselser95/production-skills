defmodule Service.Shell.Server do
  @moduledoc """
  The composition root: metrics, readiness, the journal, the ledger writer and the HTTP listener, in that start order
  (so the listener stops first). Every process has a name derived from the `:prefix` option, so several servers can run
  in one VM (the tests do). Draining flips readiness BEFORE anything stops; the listener then finishes the requests
  in flight (`shutdown_timeout`) and refuses new connections.
  """

  use Supervisor

  alias Service.Orchestration.LedgerServer
  alias Service.Shell.{Config, Lifecycle, MemoryStore, Metrics, Observability, Router}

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
      logs: Keyword.get(opts, :logs, :stdio),
      call_timeout: 5000
    }

    store = Keyword.get(opts, :store, {MemoryStore, name.(MemoryStore)})

    children = [
      child(:metrics, {Metrics, name: ctx.metrics, revision: config.revision}),
      child(:lifecycle, {Lifecycle, name: ctx.lifecycle}),
      child(:store, {MemoryStore, name: name.(MemoryStore)}),
      child(
        :ledger,
        {LedgerServer,
         name: ctx.ledger,
         store: store,
         telemetry: {Observability, ctx.metrics},
         idempotency_window: config.idempotency_window}
      ),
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

    # rest_for_one: the order above is the dependency order. A crashed store restarts the writer behind it (and the
    # listener), a crashed writer restarts the listener; the writer rebuilds itself from the store when it starts.
    Supervisor.init(children, strategy: :rest_for_one)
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
