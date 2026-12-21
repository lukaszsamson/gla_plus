defmodule GlaPlus.Step171GlobalResolverTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Replay, Scenario}
  import GlaPlus.ReplayRuns

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 240_000
  @file_ "test/fixtures/global_resolver.ex"

  test "a custom resolver decides between two owners" do
    scenario =
      Scenario.new(%{
        name: "shared_custom",
        files: [@file_],
        nodes: [left: [:alice], right: [:bob]],
        clients: [
          alice: {Fix.GlobalResolver, :first, [{:pid, :bob}]},
          bob: {Fix.GlobalResolver, :second, []}
        ],
        keep_alive: [:alice, :bob],
        bounds: %{max_spawns: 1},
        finally: [{Fix.GlobalResolver, :not_both}]
      })

    r = Check.run(scenario)
    assert r.kind == :counterexample, Check.format(r)
    path = Path.expand(Path.join(r.dir, "replay.exs"))
    File.write!(path, Replay.script(r, scenario))
    assert reproduced(path) =~ "bob: {:ok, :yes}"

    dir =
      changed_program(path, @file_, "_remote, local), do: local", "remote, _local), do: remote")

    could_not(path, ~r/spawned1, ret/, dir)
  end

  test "a registrar reconnecting from a stale peer list is refused" do
    scenario =
      Scenario.new(%{
        name: "shared_stale",
        files: [@file_],
        nodes: [left: [:alice], right: [:bob]],
        clients: [
          alice: {Fix.GlobalResolver, :stale, [{:pid, :bob}]},
          bob: {Fix.GlobalResolver, :idle, []}
        ],
        keep_alive: [:alice, :bob],
        finally: [{Fix.GlobalResolver, :stays_apart}]
      })

    r = Check.run(scenario)
    assert r.kind == :counterexample, Check.format(r)
    assert_raise ArgumentError, ~r/stale peer list/, fn -> Replay.script(r, scenario) end
  end
end
