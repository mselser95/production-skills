defmodule Service.Shell.ServerTest do
  use ExUnit.Case, async: true

  alias Service.Shell.{Config, Server}
  alias Service.TestHttp

  defp boot(env \\ %{}, opts \\ []) do
    {:ok, config} = Config.from(Map.merge(%{"SVC_PORT" => "0", "SVC_DRAIN_MILLIS" => "0"}, env))
    prefix = :"svc#{System.unique_integer([:positive])}"
    {:ok, device} = StringIO.open("")
    sup = start_supervised!({Server, [config, Keyword.merge([prefix: prefix, logs: device], opts)]})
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
    Process.exit(old, :kill)
    wait_new(:"Elixir.crash_t.Ledger", old, 100)
    # the listener restarts behind the writer (rest_for_one): ask the supervisor for its new port
    port = wait_port(sup, port, 100)
    assert %{status: 200, body: "7\n"} = TestHttp.request(port, "GET", "/balance")
    assert %{status: 200, body: "duplicate\n"} = TestHttp.request(port, "POST", "/deposit?id=a&amount=5")
    assert %{status: 200, body: "7\n"} = TestHttp.request(port, "GET", "/balance")
  end

  defp wait_port(_sup, _old, 0), do: flunk("the listener did not come back")

  defp wait_port(sup, old, n) do
    port = try_port(sup)

    if is_integer(port) and port != old do
      port
    else
      Process.sleep(20)
      wait_port(sup, old, n - 1)
    end
  end

  defp try_port(sup) do
    Server.port(sup)
  catch
    _kind, _reason -> nil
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
end
