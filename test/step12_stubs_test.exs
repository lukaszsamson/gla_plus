defmodule GlaPlus.Step12StubsTest do
  @moduledoc """
  Stubs: a scenario replaces functions the model cannot run (clock, unique
  integers, later the network) by Elixir functions written for the model.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.Check
  alias GlaPlus.TLC.Value

  @moduletag :tlc
  @moduletag timeout: 600_000

  defp scenario(name, stubs) do
    %{
      name: name,
      files: ["test/fixtures/stubs.ex"],
      clients: [c1: {Fix.Clocked, :stamp, [:a]}],
      bounds: %{max_mailbox: 1, min_int: 0, max_int: 99},
      props: "scenarios/results_props.tla",
      observe: true,
      stubs: stubs
    }
  end

  defp results(r) do
    for obs <- r.terminals do
      ["ok", v] = Value.get(obs, {:mv, "c1"})
      Value.to_elixir(v)
    end
    |> Enum.sort()
  end

  test "without stubs the clock is unsupported" do
    r = Check.run(scenario("stubs_none", %{}))
    assert r.kind == :unsupported
    assert r.reason =~ "System.system_time/1"
  end

  @tag :full
  test "a public and a private function are replaced, and the result says so" do
    r =
      Check.run(
        scenario("stubs_fixed", %{
          {System, :system_time, 1} => {Fix.ClockStub, :system_time},
          {Fix.Clocked, :fresh, 0} => {Fix.ClockStub, :fresh}
        })
      )

    assert r.kind == :pass, Check.format(r)
    assert results(r) == [{:a, 0, 7}]

    assert "System.system_time/1 is replaced by the scenario's stub Fix.ClockStub.system_time/1" in r.assumptions

    assert Enum.any?(r.assumptions, &(&1 =~ "Fix.Clocked.fresh/0 is replaced"))
  end

  test "a stub may leave the value to the model checker" do
    r =
      Check.run(
        scenario("stubs_choice", %{
          {System, :system_time, 1} => {Fix.ClockStub, :early_or_late},
          {Fix.Clocked, :fresh, 0} => {Fix.ClockStub, :fresh}
        })
      )

    assert r.kind == :pass, Check.format(r)
    assert results(r) == [{:a, 10, 7}, {:a, 20, 7}]
  end
end
