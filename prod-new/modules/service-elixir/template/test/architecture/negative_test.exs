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
    {"orchestration", "Service.Orchestration.SeenWindow.new(1)", "Service.Orchestration"},
    {"enum random", "Enum.random([1, 2])", "Enum.random"},
    {"enum shuffle", "Enum.shuffle([1, 2])", "Enum.shuffle"},
    {"enum take_random", "Enum.take_random([1, 2], 1)", "Enum.take_random"},
    {"string to_atom", "Enum.map([\"x\"], fn s -> String.to_atom(s) end)", "binary_to_atom"},
    {"string to_existing_atom", "Enum.map([\"x\"], fn s -> String.to_existing_atom(s) end)", "binary_to_existing_atom"},
    {"erlang timestamp", ":erlang.timestamp()", "timestamp"},
    {"erlang universaltime", ":erlang.universaltime()", "universaltime"},
    {"erlang localtime", ":erlang.localtime()", "localtime"},
    {"erlang date", ":erlang.date()", "date"},
    {"self", "self()", "self"},
    {"node", "node()", "node"},
    {"erlang whereis", ":erlang.whereis(:x)", "whereis"},
    {"erlang start_timer", ":erlang.start_timer(1, :x, :y)", "start_timer"},
    {"erlang binary_to_atom", "Enum.map([\"x\"], fn s -> :erlang.binary_to_atom(s) end)", "binary_to_atom"},
    {"process info", "Process.info(:x, :links)", "Process.info"},
    {"list to_atom", "Enum.map([~c\"x\"], fn l -> List.to_atom(l) end)", "list_to_atom"},
    {"list to_existing_atom", "Enum.map([~c\"x\"], fn l -> List.to_existing_atom(l) end)", "list_to_existing_atom"}
  ]

  defp wrap(zone, n, body), do: "defmodule Service.#{zone}.Planted#{n} do\n  def f do\n    #{body}\n  end\nend\n"

  test "pure BIFs, arithmetic, guards and the data modules stay clean in the core" do
    body =
      "x = Enum.sort([3, 1]) ++ [length([1]), abs(-1), min(1, 2), div(4, 2), rem(5, 2), map_size(%{})]\n    String.upcase(\"a\") <> Integer.to_string(hd(x)) <> Integer.to_string(Map.get(%{}, :k, 1))"

    assert Arch.judge_source(wrap("Core", 300, body)) == []
  end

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
        {"sleep", "Process.sleep(5)", "Process"},
        {"enum random", "Enum.random([1, 2])", "Enum.random"},
        {"string to_atom", "Enum.map([\"x\"], fn s -> String.to_atom(s) end)", "binary_to_atom"},
        {"list to_atom", "Enum.map([~c\"x\"], fn l -> List.to_atom(l) end)", "list_to_atom"},
        {"erlang timestamp", ":erlang.timestamp()", "timestamp"},
        {"erlang localtime", ":erlang.localtime()", "localtime"},
        {"erlang node", "node()", "node"},
        {"erlang whereis", ":erlang.whereis(:x)", "whereis"}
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
