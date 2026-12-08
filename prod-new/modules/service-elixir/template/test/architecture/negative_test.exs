defmodule Service.ArchitectureNegativeTest do
  use ExUnit.Case, async: false

  alias Service.Arch

  # every planted violation must be caught, by the rule that names it; the honest control must stay clean
  @core_families [
    {"system", "System.get_env(\"X\")", "System"},
    {"io", "IO.puts(\"x\")", "IO"},
    {"file", "File.read(\"/etc/hosts\")", "File"},
    {"send", "send(self(), :x)", "send"},
    {"spawn", "spawn(fn -> :ok end)", "spawn"},
    {"clock", "DateTime.utc_now()", "DateTime"},
    {"erlang clock", ":erlang.system_time()", "system_time"},
    {"random", ":rand.uniform()", "rand"},
    {"uniq", "make_ref()", "make_ref"},
    {"process dict", "Process.put(:k, 1)", "Process"},
    {"ets", ":ets.new(:t, [])", "ets"},
    {"genserver", "GenServer.call(self(), :x)", "GenServer"},
    {"logger", "require Logger\n    Logger.error(\"x\")", "Logger"},
    {"app env", "Application.get_env(:service, :k)", "Application"},
    {"os env", ":os.getenv()", "os"},
    {"vendor", "Plug.Conn.send_resp(nil, 200, \"x\")", "Plug"},
    {"telemetry", ":telemetry.execute([:a], %{}, %{})", "telemetry"},
    {"shell", "Service.Shell.Config.from(%{})", "Service.Shell"},
    {"orchestration", "Service.Orchestration.SeenWindow.new(1)", "Service.Orchestration"}
  ]

  defp wrap(zone, n, body), do: "defmodule Service.#{zone}.Planted#{n} do\n  def f do\n    #{body}\n  end\nend\n"

  test "the honest core module stays clean" do
    src = wrap("Core", 0, "Enum.map([1, 2], &(&1 + 1)) |> Map.new(&{&1, :queue.new()}) |> Map.keys() |> length()")
    assert Arch.judge_source(src) == []
  end

  for {{name, body, needle}, n} <- Enum.with_index(@core_families, 1) do
    test "core violation caught: #{name}" do
      found = Arch.judge_source(wrap("Core", unquote(n), unquote(body)))
      assert Enum.any?(found, fn {_m, msg} -> msg =~ unquote(needle) end), inspect(found)
    end
  end

  test "the honest orchestration module stays clean" do
    src =
      wrap(
        "Orchestration",
        100,
        "Service.Core.Ledger.empty() |> Map.from_struct() |> map_size() |> GenServer.whereis()"
      )

    assert Arch.judge_source(src) == []
  end

  for {name, body, needle} <- [
        {"shell", "Service.Shell.Config.from(%{})", "Service.Shell"},
        {"plug", "Plug.Conn.send_resp(nil, 200, \"x\")", "Plug"},
        {"telemetry", ":telemetry.execute([:a], %{}, %{})", "telemetry"},
        {"system", "System.get_env(\"X\")", "System"},
        {"io", "IO.puts(\"x\")", "IO"},
        {"sleep", "Process.sleep(5)", "Process"}
      ] do
    test "orchestration violation caught: #{name}" do
      found = Arch.judge_source(wrap("Orchestration", System.unique_integer([:positive]), unquote(body)))
      assert Enum.any?(found, fn {_m, msg} -> msg =~ unquote(needle) end), inspect(found)
    end
  end

  test "an environment read outside Service.Shell.Config is caught, inside the shell zone too" do
    for body <- [
          "System.get_env(\"X\")",
          "System.fetch_env(\"X\")",
          "Application.get_env(:a, :b)",
          ":os.getenv(~c\"X\")"
        ] do
      found = Arch.judge_source(wrap("Shell", System.unique_integer([:positive]), body))
      assert Enum.any?(found, fn {_m, msg} -> msg =~ "environment" end), "#{body}: #{inspect(found)}"
    end
  end

  test "a shell module that does not read the environment is clean" do
    assert Arch.judge_source(wrap("Shell", 200, "System.version()")) == []
  end
end
