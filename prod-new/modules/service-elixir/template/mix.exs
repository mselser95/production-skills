defmodule Service.MixProject do
  use Mix.Project

  def project do
    [
      app: :service,
      version: "0.1.0",
      elixir: "== 1.20.0",
      elixirc_paths: elixirc_paths(Mix.env()),
      elixirc_options: [warnings_as_errors: true],
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      releases: [service: [include_executables_for: [:unix], strip_beams: true]],
      aliases: aliases()
    ]
  end

  def application do
    [extra_applications: [:logger, :crypto]] ++ application_module(Mix.env())
  end

  def cli do
    [preferred_envs: [check: :test, architecture: :test]]
  end

  # the listener is started by the test that needs it, never by `mix test`
  defp application_module(:test), do: []
  defp application_module(_env), do: [mod: {Service.Shell.Application, []}]

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  defp deps do
    [
      {:bandit, "== 1.15.0"},
      {:plug, "== 1.20.4"},
      {:telemetry, "== 1.4.0"},
      {:stream_data, "== 1.4.0", only: :test},
      {:sbom, "== 0.12.1", only: :dev, runtime: false},
      # sbom 0.12.1 resolves hex_core 0.21.1, which carries two advisories (a Windows browser launch and an OAuth
      # token sent to any configured repository); neither is reachable from a build-time SBOM, but the lock should not
      # hold a known-bad version, so the fixed 0.22.0 is forced. Drop this line when sbom allows hex_core 0.22.
      {:hex_core, "== 0.22.0", only: :dev, runtime: false, override: true}
    ]
  end

  defp aliases do
    [
      check: ["format --check-formatted", "compile --force --warnings-as-errors", "test"],
      architecture: ["test test/architecture"]
    ]
  end
end
