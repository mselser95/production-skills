defmodule Service.Orchestration.SeenWindowTest do
  use ExUnit.Case, async: true

  alias Service.Orchestration.SeenWindow

  test "the oldest id is evicted when the window overflows" do
    w = Enum.reduce(["a", "b", "c"], SeenWindow.new(2), &SeenWindow.add(&2, &1))
    refute SeenWindow.member?(w, "a")
    assert SeenWindow.member?(w, "b")
    assert SeenWindow.member?(w, "c")
  end

  test "the size never exceeds the capacity whatever is added" do
    w = Enum.reduce(1..500, SeenWindow.new(7), &SeenWindow.add(&2, Integer.to_string(&1)))
    assert SeenWindow.size(w) == 7
  end

  test "adding a known id changes nothing" do
    w = SeenWindow.new(2) |> SeenWindow.add("a") |> SeenWindow.add("b")
    assert SeenWindow.add(w, "a") == w
    assert SeenWindow.member?(SeenWindow.add(w, "a"), "b")
  end

  test "a window must hold at least one id" do
    assert_raise ArgumentError, fn -> SeenWindow.new(0) end
    assert_raise ArgumentError, fn -> SeenWindow.new(-1) end
  end
end
