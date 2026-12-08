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
end
