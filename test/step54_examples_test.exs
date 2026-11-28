defmodule GlaPlus.Step54ExamplesTest do
  @moduledoc """
  The example of the getting-started guide, as the guide runs it, and
  what the scenario refuses.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Replay, Scenario}

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 300_000

  test "the lost update is found, and its schedule runs on the BEAM" do
    scenario = Scenario.load("examples/counter/lost_update.exs")
    r = Check.run(scenario)
    assert r.kind == :counterexample and r.property == "NoLostIncrement", Check.format(r)
    assert Enum.sort(r.terminals) == [1, 2]

    # where the time went is said for every run of TLC
    assert [{"MC", _}, {"outcomes", _}] = r.stats.tlc_runs
    assert r.stats.tlc_ms == r.stats.tlc_runs |> Enum.map(&elem(&1, 1)) |> Enum.sum()

    path = Path.join(r.dir, "replay.exs")
    File.write!(path, Replay.script(r, scenario, alice: {:ok, :ok}, bob: {:ok, :ok}))
    # (paths in the script are relative to the project)
    refute File.read!(path) =~ File.cwd!()
    {out, status} = System.cmd("elixir", [path], stderr_to_stdout: true)
    assert status == 0, out
    assert out =~ "REPRODUCED"
  end

  test "the repair passes, in one run of TLC" do
    r = Check.run(Scenario.load("examples/counter/repaired.exs"))
    assert r.kind == :pass and r.exhaustive, Check.format(r)
    assert r.terminals == [2]
    # the run that checked the property has seen a finished run: no second one
    assert [{"MC", _}] = r.stats.tlc_runs
  end

  test "a bound that is misspelt is an error, not the default" do
    scenario = %{name: "typo", clients: [c1: {Kernel, :self, []}], bounds: %{max_spawn: 5}}

    assert_raise ArgumentError, ~r/unknown bounds \[:max_spawn\]/, fn ->
      Scenario.new(scenario)
    end
  end

  test "floats: takes nil or :fractions" do
    scenario = %{name: "f", clients: [c1: {Kernel, :self, []}], floats: true}
    assert_raise ArgumentError, ~r/floats:/, fn -> Scenario.new(scenario) end
  end
end
