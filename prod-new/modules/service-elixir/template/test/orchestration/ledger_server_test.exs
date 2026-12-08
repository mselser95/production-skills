defmodule Service.Orchestration.LedgerServerTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Service.Core.Event
  alias Service.Fakes
  alias Service.Orchestration.LedgerServer

  defp dep(id, amount), do: %Event{id: id, kind: :deposit, amount: amount}
  defp wd(id, amount), do: %Event{id: id, kind: :withdraw, amount: amount}

  defp start(opts \\ []) do
    base = [store: {Fakes.Store, self()}, telemetry: {Fakes.Telemetry, self()}]
    pid = start_supervised!(Supervisor.child_spec({LedgerServer, Keyword.merge(base, opts)}, id: make_ref()))
    # starting recovers from the (empty) journal and publishes the balance once
    if Keyword.has_key?(opts, :telemetry), do: :ok, else: assert_receive({:balance, 0})
    pid
  end

  defp drain_mailbox(acc \\ []) do
    receive do
      msg -> drain_mailbox([msg | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  test "an applied deposit is journaled, counted and published, in one span" do
    server = start()
    assert {:ok, :applied} = LedgerServer.apply_event(server, dep("a", 5))
    assert LedgerServer.balance(server) == 5

    assert drain_mailbox() == [
             {:span, "svc.deposit"},
             {:append, dep("a", 5)},
             {:balance, 5},
             {:command, "deposit", :applied}
           ]
  end

  test "a rejected or duplicate command is counted but never journaled" do
    server = start()
    assert {:ok, :rejected} = LedgerServer.apply_event(server, wd("a", 1))
    assert {:ok, :applied} = LedgerServer.apply_event(server, dep("b", 3))
    assert {:ok, :duplicate} = LedgerServer.apply_event(server, dep("b", 3))
    assert {:ok, :invalid} = LedgerServer.apply_event(server, dep("c", 0))
    msgs = drain_mailbox()
    assert Enum.count(msgs, &match?({:append, _}, &1)) == 1
    assert {:command, "withdraw", :rejected} in msgs
    assert {:command, "deposit", :duplicate} in msgs
    assert {:command, "deposit", :invalid} in msgs
  end

  test "a failing journal leaves the state unchanged and is counted as a failed command" do
    server = start(store: {Fakes.FailingStore, self()})
    assert {:error, {:journal, :disk_full}} = LedgerServer.apply_event(server, dep("a", 5))
    assert LedgerServer.balance(server) == 0
    assert {:command_failed, "deposit"} in drain_mailbox()
    assert Process.alive?(server)
  end

  test "a journal that raises is the same failure, and the writer survives it" do
    server = start(store: {Fakes.RaisingStore, self()})

    assert {:error, {:journal, %RuntimeError{message: "journal exploded"}}} =
             LedgerServer.apply_event(server, dep("a", 5))

    assert LedgerServer.balance(server) == 0
  end

  test "a failing counter does not hide the journal failure, and does not undo an applied command" do
    broken = start(store: {Fakes.FailingStore, self()}, telemetry: {Fakes.BrokenTelemetry, self()})
    assert {:error, {:journal, :disk_full}} = LedgerServer.apply_event(broken, dep("a", 5))

    ok_store = start(telemetry: {Fakes.BrokenTelemetry, self()})
    assert {:ok, :applied} = LedgerServer.apply_event(ok_store, dep("a", 5))
    assert LedgerServer.balance(ok_store) == 5
  end

  test "a duplicate inside the window is not applied and one outside it is applied again" do
    server = start(idempotency_window: 2)
    assert {:ok, :applied} = LedgerServer.apply_event(server, dep("a", 1))
    assert {:ok, :duplicate} = LedgerServer.apply_event(server, dep("a", 1))
    assert {:ok, :applied} = LedgerServer.apply_event(server, dep("b", 1))
    assert {:ok, :applied} = LedgerServer.apply_event(server, dep("c", 1))
    # "a" has left the window of two
    assert {:ok, :applied} = LedgerServer.apply_event(server, dep("a", 1))
    assert LedgerServer.balance(server) == 4
  end

  test "the default window is 100000" do
    assert LedgerServer.default_window() == 100_000
  end

  test "recovering from the journal rebuilds balance and window, publishes the balance once and journals nothing" do
    server = start()
    journal = [dep("a", 10), wd("b", 3), dep("c", 4)]
    assert :ok = LedgerServer.recover(server, journal)
    assert LedgerServer.balance(server) == 11
    assert drain_mailbox() == [{:balance, 11}]
    assert {:ok, :duplicate} = LedgerServer.apply_event(server, dep("a", 10))
    assert {:ok, :duplicate} = LedgerServer.apply_event(server, wd("b", 3))
    refute {:append, dep("a", 10)} in drain_mailbox()
  end

  # a recovery that fails stops the writer: trap exits and watch it instead of supervising it
  defp start_unsupervised(opts) do
    Process.flag(:trap_exit, true)
    base = [store: {Fakes.Store, self()}, telemetry: {Fakes.Telemetry, self()}]
    {:ok, pid} = LedgerServer.start_link(Keyword.merge(base, opts))
    pid
  end

  describe "a journal entry the core does not admit" do
    @max Service.Core.Ledger.max_balance()
    @refused [
      {"an invalid event",
       [
         %Event{id: "a", kind: :deposit, amount: 1},
         %Event{id: "b", kind: :deposit, amount: 123_456},
         %Event{id: "c", kind: :deposit, amount: 0}
       ], 2, "c"},
      {"a withdrawal the balance cannot cover",
       [%Event{id: "a", kind: :deposit, amount: 5}, %Event{id: "b", kind: :withdraw, amount: 123_456}], 1, "b"},
      {"a deposit past the balance cap",
       [%Event{id: "a", kind: :deposit, amount: @max}, %Event{id: "b", kind: :deposit, amount: 123_456}], 1, "b"},
      {"something that is not an event", [%Event{id: "a", kind: :deposit, amount: 1}, %{bogus: true}], 1, nil}
    ]

    for {label, journal, index, id} <- @refused do
      test "#{label} stops the writer at startup, names the entry and publishes nothing" do
        pid = start_unsupervised(store: {Fakes.FixedStore, unquote(Macro.escape(journal))})
        ref = Process.monitor(pid)
        assert_receive {:DOWN, ^ref, :process, ^pid, reason}, 2000
        assert reason == {:journal_refused, unquote(index), unquote(id)}
        refute inspect(reason) =~ "123456"
        refute_received {:balance, _}
      end

      test "#{label} makes recover/2 fail and stops the writer, which never serves the partial ledger" do
        pid = start_unsupervised([])
        assert_receive {:balance, 0}
        ref = Process.monitor(pid)

        assert {:error, {:journal_refused, unquote(index), unquote(id)}} =
                 LedgerServer.recover(pid, unquote(Macro.escape(journal)))

        assert_receive {:DOWN, ^ref, :process, ^pid, _reason}, 2000
        refute_received {:balance, _}
      end
    end
  end

  describe "replay applies every journal entry" do
    test "an id the journal holds twice (it left the window between the two) is applied twice, whatever the window" do
      live = start(idempotency_window: 1)
      for e <- [dep("a", 5), dep("b", 7), dep("a", 5)], do: assert({:ok, :applied} = LedgerServer.apply_event(live, e))
      assert LedgerServer.balance(live) == 17
      journal = for {:append, e} <- drain_mailbox(), do: e
      assert length(journal) == 3

      bigger = start(idempotency_window: 3)
      assert :ok = LedgerServer.recover(bigger, journal)
      assert LedgerServer.balance(bigger) == 17
    end

    test "an id's place in the rebuilt window is that of its last occurrence" do
      live = start(idempotency_window: 1)
      for e <- [dep("a", 1), dep("b", 1), dep("a", 1)], do: {:ok, :applied} = LedgerServer.apply_event(live, e)
      journal = for {:append, e} <- drain_mailbox(), do: e

      server = start(idempotency_window: 3)
      assert :ok = LedgerServer.recover(server, journal)
      # the window now holds [b, a]; two more ids push the OLDEST out, which is b
      assert {:ok, :applied} = LedgerServer.apply_event(server, dep("c", 1))
      assert {:ok, :applied} = LedgerServer.apply_event(server, dep("d", 1))
      assert {:ok, :duplicate} = LedgerServer.apply_event(server, dep("a", 1))
      assert {:ok, :applied} = LedgerServer.apply_event(server, dep("b", 1))
    end
  end

  describe "the rebuilt window" do
    defp history do
      gen all(
            id <- member_of(["a", "b", "c", "d", "e", "f"]),
            kind <- member_of([:deposit, :withdraw]),
            amount <- integer(1..9)
          ) do
        %Event{id: id, kind: kind, amount: amount}
      end
    end

    defp window_of(server), do: :sys.get_state(server).seen

    defp live_run(events, size) do
      server = start(idempotency_window: size)
      for e <- events, do: {:ok, _outcome} = LedgerServer.apply_event(server, e)
      journal = for {:append, e} <- drain_mailbox(), do: e
      {server, journal}
    end

    property "rebuilt with the SAME size it equals the live window: members and order" do
      check all(events <- list_of(history(), max_length: 40), size <- integer(1..5), max_runs: 40) do
        {live, journal} = live_run(events, size)
        rebuilt = start(idempotency_window: size)
        :ok = LedgerServer.recover(rebuilt, journal)
        drain_mailbox()
        assert :queue.to_list(window_of(rebuilt).order) == :queue.to_list(window_of(live).order)
        assert window_of(rebuilt).ids == window_of(live).ids
        assert LedgerServer.balance(rebuilt) == LedgerServer.balance(live)
      end
    end

    property "rebuilt with a LARGER size it holds the last distinct ids, ordered by their last occurrence" do
      check all(
              events <- list_of(history(), max_length: 40),
              size <- integer(1..3),
              extra <- integer(0..4),
              max_runs: 40
            ) do
        {live, journal} = live_run(events, size)
        rebuilt = start(idempotency_window: size + extra)
        :ok = LedgerServer.recover(rebuilt, journal)
        drain_mailbox()

        expected =
          journal |> Enum.map(& &1.id) |> Enum.reverse() |> Enum.uniq() |> Enum.take(size + extra) |> Enum.reverse()

        assert :queue.to_list(window_of(rebuilt).order) == expected
        assert LedgerServer.balance(rebuilt) == LedgerServer.balance(live)
      end
    end
  end

  test "recover/2 on a server that already has state resets it: the journal given is the whole truth, never folded on top" do
    server = start()
    assert {:ok, :applied} = LedgerServer.apply_event(server, dep("a", 5))
    drain_mailbox()
    assert :ok = LedgerServer.recover(server, [dep("b", 3)])
    assert LedgerServer.balance(server) == 3
    assert drain_mailbox() == [{:balance, 3}]
    # "a" is no longer remembered, and recovering the same journal again changes nothing
    assert {:ok, :applied} = LedgerServer.apply_event(server, dep("a", 5))
    assert :ok = LedgerServer.recover(server, [dep("b", 3)])
    assert LedgerServer.balance(server) == 3
  end

  describe "the readiness signal" do
    test "false from the start, true only once the journal is folded and the balance published" do
      {:ok, _pid} = start_gated()
      assert_receive {:recovered, false}
      assert_receive {:recovering, gate}
      refute_received {:recovered, true}
      send(gate, :release)
      assert_receive {:recovered, true}
    end

    test "false and never true after a recovery that failed" do
      pid = start_unsupervised(store: {Fakes.FixedStore, [wd("a", 1)]}, readiness: {Fakes.Readiness, self()})
      ref = Process.monitor(pid)
      assert_receive {:DOWN, ^ref, :process, ^pid, _reason}, 2000
      assert_received {:recovered, false}
      refute_received {:recovered, true}
    end

    test "recover/2 drops it for the duration of the fold and raises it again when done" do
      pid = start_unsupervised(readiness: {Fakes.Readiness, self()})
      assert_receive {:recovered, true}
      assert :ok = LedgerServer.recover(pid, [dep("a", 1)])
      assert_received {:recovered, false}
      assert_received {:recovered, true}
    end

    defp start_gated do
      pid = start_unsupervised(store: {Fakes.GatedStore, self()}, readiness: {Fakes.Readiness, self()})
      {:ok, pid}
    end
  end

  describe "supervised recovery" do
    defp boot_pair(window) do
      n = System.unique_integer([:positive])
      store = :"rs_store_#{n}"
      writer = :"rs_writer_#{n}"

      children = [
        %{id: :store, start: {Fakes.ListStore, :start_link, [store]}},
        %{
          id: :writer,
          start:
            {LedgerServer, :start_link,
             [
               [
                 name: writer,
                 store: {Fakes.ListStore, store},
                 telemetry: {Fakes.Telemetry, self()},
                 idempotency_window: window
               ]
             ]}
        }
      ]

      start_supervised!(%{
        id: make_ref(),
        start: {Supervisor, :start_link, [children, [strategy: :rest_for_one]]},
        type: :supervisor
      })

      {store, writer}
    end

    defp kill_and_wait(name) do
      old = Process.whereis(name)
      Process.exit(old, :kill)
      wait_new(name, old, 100)
    end

    defp wait_new(_name, _old, 0), do: flunk("the process did not restart")

    defp wait_new(name, old, n) do
      case Process.whereis(name) do
        pid when is_pid(pid) and pid != old -> pid
        _ -> Process.sleep(20) && wait_new(name, old, n - 1)
      end
    end

    test "a crashed writer restarts from the journal: the balance matches it and a replayed id is a duplicate" do
      {store, writer} = boot_pair(100)

      for {id, amount} <- [{"a", 1}, {"b", 2}, {"c", 3}],
          do: {:ok, :applied} = LedgerServer.apply_event(writer, dep(id, amount))

      assert LedgerServer.balance(writer) == 6
      drain_mailbox()

      kill_and_wait(writer)

      assert LedgerServer.balance(writer) == Enum.sum(for e <- Fakes.ListStore.events(store), do: e.amount)
      assert LedgerServer.balance(writer) == 6
      assert {:ok, :duplicate} = LedgerServer.apply_event(writer, dep("a", 1))
      assert LedgerServer.balance(writer) == 6
      assert_received {:balance, 6}
    end

    test "the rebuilt balance is published exactly once" do
      {_store, writer} = boot_pair(100)
      {:ok, :applied} = LedgerServer.apply_event(writer, dep("a", 5))
      drain_mailbox()
      kill_and_wait(writer)
      assert LedgerServer.balance(writer) == 5
      msgs = drain_mailbox()
      assert Enum.count(msgs, &match?({:balance, _}, &1)) == 1
      assert {:balance, 5} in msgs
    end

    test "the window is rebuilt from the journal's last ids in order, so the bound applies" do
      {_store, writer} = boot_pair(2)
      for id <- ["a", "b", "c"], do: {:ok, :applied} = LedgerServer.apply_event(writer, dep(id, 1))
      kill_and_wait(writer)
      assert LedgerServer.balance(writer) == 3
      assert {:ok, :duplicate} = LedgerServer.apply_event(writer, dep("c", 1))
      assert {:ok, :duplicate} = LedgerServer.apply_event(writer, dep("b", 1))
      # "a" left the window of two before the crash, so it is a new event after it too
      assert {:ok, :applied} = LedgerServer.apply_event(writer, dep("a", 1))
    end

    test "a store crash restarts the writer too, and its balance is the journal's" do
      {store, writer} = boot_pair(100)
      {:ok, :applied} = LedgerServer.apply_event(writer, dep("a", 5))
      old = Process.whereis(writer)
      Process.exit(Process.whereis(store), :kill)
      new = wait_new(writer, old, 100)
      assert new != old
      assert LedgerServer.balance(writer) == Enum.sum(for e <- Fakes.ListStore.events(store), do: e.amount)
    end
  end
end
