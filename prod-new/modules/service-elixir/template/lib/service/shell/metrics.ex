defmodule Service.Shell.Metrics do
  @moduledoc """
  The metric registry and its Prometheus text exposition. Series: `svc_build_info{revision}`,
  `svc_commands_total{command,outcome}` and `svc_ledger_balance_minor` (and `svc_ready`, appended by the router, which owns readiness); the checked-in manifest
  `observability/emitted-metrics.yaml` is compared with the scrape by a test, in both directions.
  """

  use Agent

  @outcomes [:applied, :duplicate, :rejected, :invalid, :failed]

  @spec start_link(keyword()) :: Agent.on_start()
  def start_link(opts) do
    revision = Keyword.fetch!(opts, :revision)
    # every (command, outcome) series starts at 0, so a first failure is an increase and not a series that appears at 1
    zeros = for command <- ["deposit", "withdraw"], outcome <- @outcomes, into: %{}, do: {{command, outcome}, 0}
    Agent.start_link(fn -> %{revision: revision, commands: zeros, balance: nil} end, Keyword.take(opts, [:name]))
  end

  @spec command(Agent.agent(), String.t(), atom()) :: :ok
  def command(agent, command, outcome) do
    Agent.update(agent, fn s -> %{s | commands: Map.update(s.commands, {command, outcome}, 1, &(&1 + 1))} end)
  end

  @spec balance(Agent.agent(), non_neg_integer()) :: :ok
  def balance(agent, minor_units), do: Agent.update(agent, &%{&1 | balance: minor_units})

  @spec scrape(Agent.agent()) :: String.t()
  def scrape(agent) do
    state = Agent.get(agent, & &1)

    commands =
      for {{command, outcome}, n} <- Enum.sort(state.commands) do
        ~s(svc_commands_total{command="#{command}",outcome="#{outcome}"} #{n}\n)
      end

    balance = if state.balance, do: ["svc_ledger_balance_minor #{state.balance}\n"], else: []

    IO.iodata_to_binary([
      "# TYPE svc_build_info gauge\n",
      ~s(svc_build_info{revision="#{label(state.revision)}"} 1\n),
      "# TYPE svc_commands_total counter\n",
      commands,
      "# TYPE svc_ledger_balance_minor gauge\n",
      balance
    ])
  end

  defp label(value),
    do: value |> String.replace("\\", "\\\\") |> String.replace("\"", "\\\"") |> String.replace("\n", "\\n")
end
