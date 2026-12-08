defmodule Service.Shell.ObservabilityContractTest do
  use ExUnit.Case, async: false

  alias Service.Shell.{Config, Server}
  alias Service.TestHttp

  @manifests Path.expand("../../observability", __DIR__)

  # the manifests are a tiny YAML subset: a list of mappings, `key: value` lines, `labels: [a, b]`
  defp declared(file) do
    @manifests
    |> Path.join(file)
    |> File.read!()
    |> String.split("\n")
    |> Enum.reduce([], fn
      "- name: " <> name, acc -> [%{name: String.trim(name), labels: []} | acc]
      "  labels: [" <> rest, [cur | acc] -> [%{cur | labels: labels(rest)} | acc]
      _line, acc -> acc
    end)
    |> Map.new(&{&1.name, &1.labels})
  end

  defp labels(rest),
    do: rest |> String.trim_trailing("]") |> String.split(",", trim: true) |> Enum.map(&String.trim/1) |> Enum.sort()

  defp scraped(text) do
    for line <- String.split(text, "\n", trim: true), not String.starts_with?(line, "#"), reduce: %{} do
      acc ->
        [series | _] = String.split(line, " ", parts: 2)

        case Regex.run(~r/\A([a-z_]+)(?:\{(.*)\})?\z/, series) do
          [_all, name] ->
            Map.put(acc, name, [])

          [_all, name, kv] ->
            Map.put(acc, name, kv |> String.split(",") |> Enum.map(&(&1 |> String.split("=") |> hd())) |> Enum.sort())
        end
    end
  end

  setup do
    test_pid = self()
    id = {__MODULE__, System.unique_integer()}

    :telemetry.attach(
      id,
      [:service, :span, :stop],
      &__MODULE__.forward/4,
      test_pid
    )

    on_exit(fn -> :telemetry.detach(id) end)
  end

  def forward(_event, _measure, meta, test_pid), do: send(test_pid, {:span, meta.name})

  defp collect_spans(acc \\ MapSet.new()) do
    receive do
      {:span, name} ->
        collect_spans(MapSet.put(acc, if(String.starts_with?(name, "http "), do: "http route", else: name)))
    after
      0 -> acc
    end
  end

  test "scraped series and emitted spans equal the declared ones" do
    {:ok, config} = Config.from(%{"SVC_PORT" => "0", "SVC_DRAIN_MILLIS" => "0"})
    {:ok, device} = StringIO.open("")
    sup = start_supervised!({Server, [config, [prefix: :contract_t, logs: device]]})
    port = Server.port(sup)

    TestHttp.request(port, "POST", "/deposit?id=a&amount=5")
    TestHttp.request(port, "POST", "/withdraw?id=b&amount=1")
    %{body: metrics} = TestHttp.request(port, "GET", "/metrics")

    assert scraped(metrics) == declared("emitted-metrics.yaml")
    assert collect_spans() == MapSet.new(Map.keys(declared("spans.yaml")))
  end

  test "a journal failure is counted as a failed command and nothing else" do
    {:ok, config} = Config.from(%{"SVC_PORT" => "0", "SVC_DRAIN_MILLIS" => "0"})
    {:ok, device} = StringIO.open("")

    sup =
      start_supervised!(
        {Server, [config, [prefix: :contract_f, logs: device, store: {Service.Fakes.FailingStore, nil}]]}
      )

    port = Server.port(sup)

    TestHttp.request(port, "POST", "/deposit?id=a&amount=5")
    %{body: metrics} = TestHttp.request(port, "GET", "/metrics")
    series = for line <- String.split(metrics, "\n"), String.starts_with?(line, "svc_commands_total"), do: line
    # every series is registered at 0; only the failed deposit has moved
    assert Enum.reject(series, &String.ends_with?(&1, " 0")) == [
             ~s(svc_commands_total{command="deposit",outcome="failed"} 1)
           ]

    assert ~s(svc_commands_total{command="deposit",outcome="applied"} 0) in series
    refute metrics =~ "svc_ledger_balance_minor 5"
  end
end
