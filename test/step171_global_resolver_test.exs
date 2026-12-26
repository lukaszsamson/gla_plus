defmodule GlaPlus.Step171GlobalResolverTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Replay, Scenario}
  import GlaPlus.ReplayRuns

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: timeout(240_000)
  @file_ "test/fixtures/global_resolver.ex"

  defp custom do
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
    path
  end

  test "a custom resolver decides between two owners" do
    path = custom()
    assert reproduced(path) =~ "bob: {:ok, :yes}"

    dir =
      changed_program(path, @file_, "_remote, local), do: local", "remote, _local), do: remote")

    could_not(path, ~r/spawned1, ret/, dir)

    not_reproduced(change(path, "end.exs", "bob: {:ok, :yes}", "bob: {:ok, :no}"))
  end

  @tag :full
  test "a resolver's step that is missing or another one" do
    path = custom()

    missing_steps(path, [
      {~r/starts a conflict resolver/, ~r/spawned1 has not been started/},
      {~r/applies the resolver's result/, ~r/no conflict of names has been decided/},
      {~r/exchange registrations/, ~r/no exchange of names has come so far/}
    ])

    start = ~r/starts a conflict resolver/
    owners = "{:pid, :bob}, {:pid, :alice}"

    could_not(
      change_step(path, "owners.exs", start, owners, "{:pid, :alice}, {:pid, :bob}"),
      ~r/no matching :global name resolver .*the local owner is on another node/
    )

    could_not(
      change_step(path, "site.exs", start, "site: :left", "site: :right"),
      ~r/no matching :global name resolver .*the local owner is on another node/
    )

    could_not(
      swap(path, "early.exs", start, ~r/\[bob\] receive takes :go/),
      ~r/step \d+: .*missing a change of names/
    )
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
