defmodule GlaPlus.Step156GlobalReplayTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Replay, Scenario}
  import GlaPlus.ReplayRuns

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: 240_000
  @fix Fix.GlobalReplay
  @file_ "test/fixtures/global_replay.ex"

  defp script(opts) do
    scenario = Scenario.new(opts)
    r = Check.run(scenario)
    assert r.kind == :counterexample, Check.format(r)
    path = Path.join(r.dir, "replay.exs")
    File.write!(path, Replay.script(r, scenario))
    Path.expand(path)
  end

  defp names(all) do
    script(%{
      name: "shared_names_#{all}",
      files: [@file_],
      nodes: [a: [:alice], b: [:bob]] ++ if(all, do: [c: [:carol]], else: []),
      clients:
        [alice: {@fix, :own, [{:pid, :bob}]}, bob: {@fix, :compete, [{:pid, :alice}]}] ++
          if(all, do: [carol: {@fix, :idle, []}], else: []),
      keep_alive: [:alice, :bob],
      connect_all: all,
      finally: [{@fix, :not_shared}]
    })
  end

  @tag :full
  test "concurrent calls to register the same name" do
    path =
      script(%{
        name: "shared_race",
        files: [@file_],
        nodes: [a: [:alice], b: [:bob]],
        clients: [alice: {@fix, :race, []}, bob: {@fix, :race, []}],
        keep_alive: [:alice, :bob],
        finally: [{@fix, :never_wins}]
      })

    assert reproduced(path) =~ "bob: {:ok, :no}"
  end

  test "send goes to the replacement owner on another node" do
    path =
      script(%{
        name: "shared_replace",
        files: [@file_],
        nodes: [a: [:alice], b: [:bob]],
        clients: [
          alice: {@fix, :original, [{:pid, :bob}]},
          bob: {@fix, :replace, [{:pid, :alice}]}
        ],
        keep_alive: [:alice, :bob],
        finally: [{@fix, :not_received}]
      })

    assert reproduced(path) =~ "alice: {:ok, true}"
  end

  @tag :full
  test "a competing registration on two peers, a lookup and removal" do
    path = names(false)
    assert reproduced(path) =~ "bob: {:ok, {:no, true, [:leader]}}"

    could_not(
      change(path, "wrong.exs", "answer: :no,", "answer: :yes,"),
      ~r/gn_register returned/
    )
  end

  @tag :full
  test "the three peers share a name and a changed program is caught" do
    path = names(true)
    assert reproduced(path) =~ "alice: {:ok, :undefined}"

    dir =
      changed_program(
        path,
        @file_,
        ":global.whereis_name(:leader)",
        ":global.whereis_name(:other)"
      )

    could_not(path, ~r/bob, gn_lookup/, dir)
  end

  test "both owners register before the exchange, then the default resolver kills one" do
    path =
      script(%{
        name: "shared_conflict",
        files: ["test/fixtures/global_races.ex"],
        nodes: [left: [:alice], right: [:bob]],
        clients: [
          alice: {Fix.GlobalRaces, :first2, [{:pid, :bob}]},
          bob: {Fix.GlobalRaces, :second2, [{:pid, :alice}]}
        ],
        keep_alive: [:alice, :bob],
        bounds: %{max_spawns: 1},
        expect_exit: [spawned1: :killed],
        finally: [{Fix.GlobalRaces, :not_both}]
      })

    assert reproduced(path) =~ "spawned1: {:exit, :killed}"
  end

  @tag :full
  test "a third name server forwards a loss report and removes a connection" do
    path =
      script(%{
        name: "shared_partition",
        files: ["test/fixtures/three_nodes.ex"],
        nodes: [a: [:alice], b: [:bob], c: [:carol]],
        clients: [
          alice: {Fix.ThreeNodes, :global_cut, [{:pid, :bob}, {:pid, :carol}]},
          bob: {Fix.ThreeNodes, :idle, [{:pid, :alice}, {:pid, :carol}]},
          carol: {Fix.ThreeNodes, :idle, [{:pid, :alice}, {:pid, :bob}]}
        ],
        keep_alive: [:alice, :bob, :carol],
        connect_all: true,
        finally: [{Fix.ThreeNodes, :separate}]
      })

    assert reproduced(path) =~ "alice: {:ok, true}"

    early =
      move_before(
        path,
        "early.exs",
        ~r/request to disconnect/,
        {~r/report of a lost connection/, 2}
      )

    could_not(early, ~r/is ahead of it on the connection/)
  end
end
