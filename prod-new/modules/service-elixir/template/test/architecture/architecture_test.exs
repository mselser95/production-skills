defmodule Service.ArchitectureTest do
  use ExUnit.Case, async: true

  alias Service.Arch

  setup_all do
    {:ok, modules: Arch.application_modules()}
  end

  test "the three zones exist and hold modules", %{modules: modules} do
    zones = modules |> Enum.map(fn {m, _beam} -> Arch.zone(m) end) |> Enum.uniq() |> Enum.sort()
    assert zones == [:core, :orchestration, :shell]
  end

  test "core imports nothing from orchestration or shell and calls only pure modules", %{modules: modules} do
    found = for {m, beam} <- modules, Arch.zone(m) == :core, v <- Arch.violations(m, beam), do: v
    assert found == []
  end

  test "orchestration calls no shell module and no vendor client", %{modules: modules} do
    found = for {m, beam} <- modules, Arch.zone(m) == :orchestration, v <- Arch.violations(m, beam), do: v
    assert found == []
  end

  test "only Service.Shell.Config reads the environment", %{modules: modules} do
    found = for {m, beam} <- modules, v <- Arch.violations(m, beam), elem(v, 1) =~ "environment", do: v
    assert found == []

    {config, beam} = List.keyfind!(modules, Service.Shell.Config, 0)
    assert {System, :get_env, 0} in Arch.imports(beam), "#{inspect(config)} must be the environment's one reader"
  end
end
