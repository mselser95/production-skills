defmodule Service.Orchestration.LedgerServer do
  @moduledoc """
  The single writer: decides with the pure core, journals BEFORE advancing the state, then reports. A failing journal
  leaves the state untouched and is counted as a failed command; the caller gets `{:error, {:journal, reason}}` and the
  process stays up. The duplicate check, the journal append and the index update happen inside one call, so they are
  serialised by the mailbox. The journal is the source of truth: when the writer starts (including a restart after a crash)
  `init/1` hands over to `handle_continue(:recover, _)`, which folds `EventStore.events/1` into the balance and the
  idempotency window with the same code `recover/2` uses, and publishes the rebuilt balance once; a call that arrives
  meanwhile waits in the mailbox, because the continue runs before any message. A crash between the append and the
  index update therefore cannot apply an event twice. The supervisor must start the store BEFORE the writer and restart
  the writer whenever the store restarts (`:rest_for_one`, see `Service.Shell.Server`).
  The mailbox is the only queue: a slow journal makes callers wait (their `GenServer.call` times out, the shell answers
  503) while requests pile up behind it; there is no admission control beyond that.
  """

  use GenServer

  alias Service.Core.{Event, Ledger}
  alias Service.Orchestration.SeenWindow

  @default_window 100_000

  @type port_ref :: {module(), term()}

  @spec default_window() :: pos_integer()
  def default_window, do: @default_window

  @doc """
  Options: `:store` and `:telemetry` (`{module, ref}`, required), `:idempotency_window` (default #{@default_window}),
  and `:name`.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    gen_opts = Keyword.take(opts, [:name])
    GenServer.start_link(__MODULE__, opts, gen_opts)
  end

  @doc "Applies one event; the whole command runs in one span named svc.deposit or svc.withdraw."
  @spec apply_event(GenServer.server(), Event.t(), map(), timeout()) ::
          {:ok, Ledger.outcome()} | {:error, {:journal, term()}}
  def apply_event(server, %Event{} = event, trace \\ %{}, timeout \\ 5000),
    do: GenServer.call(server, {:apply, event, trace}, timeout)

  @doc "Rebuilds the state from journaled events, in order, without journaling or reporting them again."
  @spec recover(GenServer.server(), Enumerable.t()) :: :ok
  def recover(server, journal), do: GenServer.call(server, {:recover, journal})

  @spec balance(GenServer.server(), timeout()) :: non_neg_integer()
  def balance(server, timeout \\ 5000), do: GenServer.call(server, :balance, timeout)

  @impl true
  def init(opts) do
    {:ok,
     %{
       ledger: Ledger.empty(),
       seen: SeenWindow.new(Keyword.get(opts, :idempotency_window, @default_window)),
       store: Keyword.fetch!(opts, :store),
       telemetry: Keyword.fetch!(opts, :telemetry)
     }, {:continue, :recover}}
  end

  @impl true
  def handle_continue(:recover, %{store: {store, ref}} = state), do: {:noreply, rebuild(state, store.events(ref))}

  @impl true
  def handle_call({:apply, event, trace}, _from, state) do
    {tel, ref} = state.telemetry
    command = Atom.to_string(event.kind)
    {reply, state} = tel.span(ref, "svc." <> command, trace, fn -> decide_and_journal(event, command, state) end)
    {:reply, reply, state}
  end

  def handle_call({:recover, journal}, _from, state), do: {:reply, :ok, rebuild(state, journal)}

  def handle_call(:balance, _from, state), do: {:reply, state.ledger.balance, state}

  # the ONE implementation of recovery: the journal's events, in order, decided against the state with the window as it
  # was; the window keeps only the last `capacity` applied ids, exactly as it did while the events were applied
  defp rebuild(state, journal) do
    state =
      Enum.reduce(journal, state, fn event, acc ->
        case Ledger.decide(acc.ledger, event, SeenWindow.member?(acc.seen, event.id)) do
          {:applied, next} -> %{acc | ledger: next, seen: SeenWindow.add(acc.seen, event.id)}
          {_other, _same} -> acc
        end
      end)

    {tel, ref} = state.telemetry
    report(fn -> tel.balance(ref, state.ledger.balance) end)
    state
  end

  defp decide_and_journal(event, command, state) do
    {tel, ref} = state.telemetry

    case Ledger.decide(state.ledger, event, SeenWindow.member?(state.seen, event.id)) do
      {:applied, next} ->
        case journal(state.store, event) do
          :ok ->
            state = %{state | ledger: next, seen: SeenWindow.add(state.seen, event.id)}

            report(fn ->
              tel.balance(ref, next.balance)
              tel.command(ref, command, :applied)
            end)

            {{:ok, :applied}, state}

          {:error, reason} ->
            report(fn -> tel.command_failed(ref, command) end)
            {{:error, {:journal, reason}}, state}
        end

      {outcome, _same} ->
        report(fn -> tel.command(ref, command, outcome) end)
        {{:ok, outcome}, state}
    end
  end

  # the journal's failure is the one the caller must see: a failing counter never replaces it
  defp journal({store, ref}, event) do
    store.append(ref, event)
  rescue
    exception -> {:error, exception}
  catch
    kind, reason -> {:error, {kind, reason}}
  end

  # reporting happens AFTER the state moved: a failing counter must neither crash the writer nor undo the command
  defp report(fun) do
    fun.()
    :ok
  rescue
    _exception -> :ok
  catch
    _kind, _reason -> :ok
  end
end
