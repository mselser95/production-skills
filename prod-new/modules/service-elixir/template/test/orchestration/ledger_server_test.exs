defmodule Service.Orchestration.LedgerServerTest do
  use ExUnit.Case, async: true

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
    journal = [dep("a", 10), wd("b", 3), dep("a", 10), wd("c", 100)]
    assert :ok = LedgerServer.recover(server, journal)
    assert LedgerServer.balance(server) == 7
    assert drain_mailbox() == [{:balance, 7}]
    assert {:ok, :duplicate} = LedgerServer.apply_event(server, dep("a", 10))
    assert {:ok, :duplicate} = LedgerServer.apply_event(server, wd("b", 3))
    refute {:append, dep("a", 10)} in drain_mailbox()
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
