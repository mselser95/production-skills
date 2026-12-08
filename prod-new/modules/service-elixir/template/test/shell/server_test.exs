defmodule Service.Shell.ServerTest do
  use ExUnit.Case, async: true

  alias Service.Shell.{Config, Server}
  alias Service.TestHttp

  defp boot(env \\ %{}, opts \\ []) do
    {:ok, config} = Config.from(Map.merge(%{"SVC_PORT" => "0", "SVC_DRAIN_MILLIS" => "0"}, env))
    prefix = :"svc#{System.unique_integer([:positive])}"
    {:ok, device} = StringIO.open("")
    opts = Keyword.merge([prefix: prefix, logs: device], opts)
    sup = start_supervised!({Server, [config, opts]})
    # the writer recovers after it started: wait for it (a call queues behind the recovery) before reading readiness
    unless Keyword.has_key?(opts, :store),
      do: Service.Orchestration.LedgerServer.balance(Module.concat(opts[:prefix], Ledger))

    {config, sup, Server.port(sup), device}
  end

  test "serves health, readiness, writes and metrics" do
    {_config, _sup, port, _device} = boot(%{"SVC_REVISION" => "t1"})
    assert %{status: 200} = TestHttp.request(port, "GET", "/healthz")
    assert %{status: 200} = TestHttp.request(port, "GET", "/readyz")
    assert %{status: 200, body: "applied\n"} = TestHttp.request(port, "POST", "/deposit?id=a&amount=5")
    assert %{status: 200, body: "duplicate\n"} = TestHttp.request(port, "POST", "/deposit?id=a&amount=5")
    assert %{status: 409} = TestHttp.request(port, "POST", "/withdraw?id=b&amount=6")
    assert %{status: 400} = TestHttp.request(port, "POST", "/deposit?id=c&amount=x")
    assert %{status: 400} = TestHttp.request(port, "POST", "/deposit?id=c")
    assert %{status: 405} = TestHttp.request(port, "GET", "/deposit?id=d&amount=1")
    assert %{status: 404} = TestHttp.request(port, "GET", "/nope")
    assert %{status: 200, body: "5\n"} = TestHttp.request(port, "GET", "/balance")

    %{status: 200, body: metrics} = TestHttp.request(port, "GET", "/metrics")
    assert metrics =~ ~s(svc_build_info{revision="t1"} 1)
    assert metrics =~ ~s(svc_commands_total{command="deposit",outcome="applied"} 1)
    assert metrics =~ ~s(svc_commands_total{command="deposit",outcome="duplicate"} 1)
    assert metrics =~ "svc_ledger_balance_minor 5"
    assert metrics =~ ~s(svc_commands_total{command="deposit",outcome="failed"} 0)
  end

  test "a query past the bound yields no parameters" do
    {_config, _sup, port, _device} = boot()
    long = String.duplicate("x", 600)
    assert %{status: 400} = TestHttp.request(port, "POST", "/deposit?id=a&amount=5&pad=#{long}")
  end

  test "readiness flips to unavailable while draining, liveness does not" do
    {config, sup, port, _device} = boot()
    Server.drain(config, sup)
    assert %{status: 503} = TestHttp.request(port, "GET", "/readyz")
    assert %{status: 200} = TestHttp.request(port, "GET", "/healthz")
  end

  test "an incoming traceparent is continued and returned" do
    {_config, _sup, port, _device} = boot()
    trace = "0af7651916cd43dd8448eb211c80319c"
    resp = TestHttp.request(port, "GET", "/healthz", [{"traceparent", "00-#{trace}-b7ad6b7169203331-01"}])
    tp = resp.headers["traceparent"]
    assert String.starts_with?(tp, "00-#{trace}-")
    refute String.contains?(tp, "b7ad6b7169203331-01")
  end

  test "a missing or malformed traceparent starts a new trace" do
    {_config, _sup, port, _device} = boot()

    for header <- [
          [],
          [{"traceparent", "garbage"}],
          [{"traceparent", "00-#{String.duplicate("0", 32)}-b7ad6b7169203331-01"}]
        ] do
      tp = TestHttp.request(port, "GET", "/healthz", header).headers["traceparent"]
      assert Regex.match?(~r/\A00-[0-9a-f]{32}-[0-9a-f]{16}-01\z/, tp)
      refute String.contains?(tp, String.duplicate("0", 32))
    end
  end

  test "a failing journal answers 503 and the process stays up" do
    {_config, _sup, port, _device} = boot(%{}, store: {Service.Fakes.FailingStore, nil})
    assert %{status: 503} = TestHttp.request(port, "POST", "/deposit?id=a&amount=5")
    assert %{status: 200, body: "0\n"} = TestHttp.request(port, "GET", "/balance")
    %{body: metrics} = TestHttp.request(port, "GET", "/metrics")
    assert metrics =~ ~s(svc_commands_total{command="deposit",outcome="failed"} 1)
  end

  defp wait_new(name, old, 0), do: flunk("#{inspect(name)} did not restart (still #{inspect(old)})")

  defp wait_new(name, old, n) do
    case Process.whereis(name) do
      pid when is_pid(pid) and pid != old -> pid
      _ -> Process.sleep(20) && wait_new(name, old, n - 1)
    end
  end

  test "a crashed writer comes back with the journal's state: same balance, a replayed id is a duplicate" do
    {_config, sup, port, _device} = boot(%{}, prefix: :crash_t)
    assert %{body: "applied\n"} = TestHttp.request(port, "POST", "/deposit?id=a&amount=5")
    assert %{body: "applied\n"} = TestHttp.request(port, "POST", "/deposit?id=b&amount=2")
    old = Process.whereis(:"Elixir.crash_t.Ledger")
    store = Process.whereis(Module.concat(:crash_t, Service.Shell.MemoryStore))
    Process.exit(old, :kill)
    wait_new(:"Elixir.crash_t.Ledger", old, 100)
    # the journal is untouched by a writer crash, and the listener is not restarted: the port is the same
    assert Process.whereis(Module.concat(:crash_t, Service.Shell.MemoryStore)) == store
    assert Server.port(sup) == port
    assert %{status: 200, body: "7\n"} = TestHttp.request(port, "GET", "/balance")
    assert %{status: 200, body: "duplicate\n"} = TestHttp.request(port, "POST", "/deposit?id=a&amount=5")
    assert %{status: 200, body: "7\n"} = TestHttp.request(port, "GET", "/balance")
  end

  test "a store crash restarts the writer behind it (rest_for_one), so the two never disagree" do
    {_config, _sup, _port, _device} = boot(%{}, prefix: :store_crash_t)
    writer = :"Elixir.store_crash_t.Ledger"
    old = Process.whereis(writer)
    Process.exit(Process.whereis(Module.concat(:store_crash_t, Service.Shell.MemoryStore)), :kill)
    assert wait_new(writer, old, 100) != old
  end

  def forward(_event, _measure, meta, test_pid), do: send(test_pid, {:span, meta})

  test "the ledger span carries the incoming trace id and is parented to the http span" do
    {_config, _sup, port, _device} = boot()
    id = {__MODULE__, System.unique_integer()}
    :telemetry.attach(id, [:service, :span, :stop], &__MODULE__.forward/4, self())
    on_exit(fn -> :telemetry.detach(id) end)
    trace = "0af7651916cd43dd8448eb211c80319c"
    TestHttp.request(port, "POST", "/deposit?id=tr1&amount=1", [{"traceparent", "00-#{trace}-b7ad6b7169203331-01"}])
    assert_receive {:span, %{name: "http POST /deposit", trace_id: ^trace, span_id: http_span}}, 2000
    assert_receive {:span, %{name: "svc.deposit", trace_id: ^trace, parent_id: ^http_span}}, 2000
  end

  test "a crash of the metrics or the readiness process leaves the journal and the ledger alone" do
    {_config, sup, port, _device} = boot(%{}, prefix: :iso_t)
    assert %{body: "applied\n"} = TestHttp.request(port, "POST", "/deposit?id=a&amount=5")
    store = Process.whereis(Module.concat(:iso_t, Service.Shell.MemoryStore))
    writer = Process.whereis(:"Elixir.iso_t.Ledger")

    for part <- [Service.Shell.Metrics, Service.Shell.Lifecycle] do
      name = Module.concat(:iso_t, part)
      old = Process.whereis(name)
      Process.exit(old, :kill)
      wait_new(name, old, 100)
    end

    assert Process.whereis(Module.concat(:iso_t, Service.Shell.MemoryStore)) == store
    assert Process.whereis(:"Elixir.iso_t.Ledger") == writer
    assert Server.port(sup) == port
    assert %{status: 200, body: "5\n"} = TestHttp.request(port, "GET", "/balance")
    assert %{status: 200, body: "duplicate\n"} = TestHttp.request(port, "POST", "/deposit?id=a&amount=5")
    assert %{status: 200} = TestHttp.request(port, "GET", "/readyz")
  end

  test "a journal that cannot be folded stops the service (fail fast) instead of serving an empty ledger" do
    Process.flag(:trap_exit, true)
    {:ok, config} = Config.from(%{"SVC_PORT" => "0", "SVC_DRAIN_MILLIS" => "0"})
    {:ok, device} = StringIO.open("")

    ExUnit.CaptureLog.capture_log(fn ->
      {:ok, sup} = Server.start_link(config, prefix: :corrupt_t, logs: device, store: {Service.Fakes.CorruptStore, nil})
      ref = Process.monitor(sup)
      assert_receive {:DOWN, ^ref, :process, ^sup, _reason}, 15_000
    end)

    refute Process.whereis(:"Elixir.corrupt_t.Ledger")
  end

  describe "readiness follows the writer's recovery" do
    test "503 while the journal is being folded, 200 once it is, 503 once draining" do
      {:ok, config} = Config.from(%{"SVC_PORT" => "0", "SVC_DRAIN_MILLIS" => "0"})
      {:ok, device} = StringIO.open("")

      sup =
        start_supervised!(
          {Server, [config, [prefix: :ready_t, logs: device, store: {Service.Fakes.GatedStore, self()}]]}
        )

      port = Server.port(sup)

      assert_receive {:recovering, gate}, 2000
      assert %{status: 503, body: "recovering\n"} = TestHttp.request(port, "GET", "/readyz")
      assert %{body: recovering_metrics} = TestHttp.request(port, "GET", "/metrics")
      assert recovering_metrics =~ "\nsvc_ready 0\n"
      assert %{status: 200} = TestHttp.request(port, "GET", "/healthz")

      send(gate, :release)
      # a call queues behind the recovery, so this returns only once it finished
      assert Service.Orchestration.LedgerServer.balance(:"Elixir.ready_t.Ledger") == 0
      assert %{status: 200, body: "ready\n"} = TestHttp.request(port, "GET", "/readyz")
      assert %{body: ready_metrics} = TestHttp.request(port, "GET", "/metrics")
      assert ready_metrics =~ "\nsvc_ready 1\n"

      Server.drain(config, sup)
      assert %{status: 503, body: "draining\n"} = TestHttp.request(port, "GET", "/readyz")
      assert %{body: draining_metrics} = TestHttp.request(port, "GET", "/metrics")
      assert draining_metrics =~ "\nsvc_ready 0\n"
    end

    test "not ready after a recovery that failed, and a restarted writer is not ready until it has recovered again" do
      Process.flag(:trap_exit, true)
      {:ok, agent} = Service.Shell.Recovery.start_link([])
      refute Service.Shell.Recovery.recovered?(agent)

      opts = [telemetry: {Service.Fakes.Telemetry, self()}, readiness: {Service.Shell.Recovery, agent}]
      bad = [%Service.Core.Event{id: "a", kind: :withdraw, amount: 1}]
      {:ok, pid} = Service.Orchestration.LedgerServer.start_link([store: {Service.Fakes.FixedStore, bad}] ++ opts)
      ref = Process.monitor(pid)
      assert_receive {:DOWN, ^ref, :process, ^pid, {:journal_refused, 0, "a"}}, 2000
      refute Service.Shell.Recovery.recovered?(agent)

      good = [%Service.Core.Event{id: "a", kind: :deposit, amount: 1}]
      {:ok, pid} = Service.Orchestration.LedgerServer.start_link([store: {Service.Fakes.FixedStore, good}] ++ opts)
      assert Service.Orchestration.LedgerServer.balance(pid) == 1
      assert Service.Shell.Recovery.recovered?(agent)
    end
  end
end
