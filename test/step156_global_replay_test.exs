defmodule GlaPlus.Step156GlobalReplayTest do
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, Replay, Scenario}
  import GlaPlus.ReplayRuns

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: timeout(240_000)
  @fix Fix.GlobalReplay
  @file_ "test/fixtures/global_replay.ex"

  defp counterexample(opts) do
    scenario = Scenario.new(opts)
    r = Check.run(scenario)
    assert r.kind == :counterexample, Check.format(r)
    {r, scenario}
  end

  defp script(opts) do
    {r, scenario} = counterexample(opts)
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

  defp race do
    %{
      name: "shared_race",
      files: [@file_],
      nodes: [a: [:alice], b: [:bob]],
      clients: [alice: {@fix, :race, []}, bob: {@fix, :race, []}],
      keep_alive: [:alice, :bob],
      finally: [{@fix, :never_wins}]
    }
  end

  defp three(name, file, {mod, [alice, bob, carol]}, law) do
    %{
      name: name,
      files: [file],
      nodes: [a: [:alice], b: [:bob], c: [:carol]],
      clients: [
        alice: {mod, alice, [{:pid, :bob}, {:pid, :carol}]},
        bob: {Fix.ThreeNodes, bob, [{:pid, :alice}, {:pid, :carol}]},
        carol: {mod, carol, [{:pid, :alice}, {:pid, :bob}]}
      ],
      keep_alive: [:alice, :bob, :carol],
      connect_all: true,
      finally: [law]
    }
  end

  defp partition(law),
    do:
      three(
        "shared_partition_#{law}",
        "test/fixtures/three_nodes.ex",
        {Fix.ThreeNodes, [:global_cut, :idle, :idle]},
        {Fix.ThreeNodes, law}
      )

  # the trace with the kind of its first name-server step changed
  defp renamed(r, kind) do
    states = :erlang.binary_to_term(r.states)

    i =
      Enum.find_index(states, fn state ->
        match?({:rec, %{"act" => "gn_" <> _}}, state.vars["last"])
      end)

    states =
      List.update_at(states, i, fn state ->
        {:rec, last} = state.vars["last"]
        put_in(state.vars["last"], {:rec, %{last | "act" => kind}})
      end)

    %{r | states: :erlang.term_to_binary(states)}
  end

  @tag :full
  test "concurrent calls to register the same name" do
    {r, scenario} = counterexample(race())
    path = Path.expand(Path.join(r.dir, "replay.exs"))
    File.write!(path, Replay.script(r, scenario))
    assert reproduced(path) =~ "bob: {:ok, :no}"

    # a kind of step that the script does not know is never passed over
    assert_raise ArgumentError, ~r/step \d+: .*not replayed \(gn_new\)/s, fn ->
      Replay.script(renamed(r, "gn_new"), scenario)
    end

    # each server's change of its table is a step of its own
    could_not(
      drop(path, "one_less.exs", ~r/the name server processes a registration change/),
      ~r/the name server of [ab] has the names/
    )

    # what the processes end with
    not_reproduced(change(path, "end.exs", "bob: {:ok, :no}", "bob: {:ok, :yes}"))
  end

  @tag :full
  test "a wrong name on one node at the end" do
    path = script(race())

    could_not(
      change(
        path,
        "end_names.exs",
        "{:b, :single} => {:\"$pid\", :alice}",
        "{:b, :single} => {:\"$pid\", :bob}"
      ),
      ~r/step the end: global names/
    )
  end

  @tag :full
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

  defp conflict do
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
  end

  @tag :full
  test "both owners register before the exchange, then the default resolver kills one" do
    path = conflict()
    assert reproduced(path) =~ "spawned1: {:exit, :killed}"

    # the exchange before the second registration
    could_not(
      move_before(path, "early.exs", ~r/exchange registrations/, ~r/\[bob\] gn_register/),
      ~r/the trace has no such|cannot arrive|name server|resolvers/
    )

    # no step of a name server at all
    none =
      Enum.reduce(1..6, path, fn i, path ->
        drop(path, "none_#{i}.exs", ~r/a name server handles|the name servers? (on|exchange)/)
      end)

    could_not(none, ~r/the name server of left/)
  end

  @tag :full
  test "each step of the exchange is needed, and in its place" do
    path = conflict()

    for {step, why} <- [
          {{~r/exchange registrations/, 1}, ~r/cannot arrive|kills/},
          {{~r/exchange registrations/, 2}, ~r/no exchange of names has come so far/},
          {{~r/applies the exchanged/, 1}, ~r/still locked/},
          {{~r/applies the exchanged/, 2}, ~r/global names|the name server of right/},
          {{~r/handles a nodedown/, 1}, ~r/name server of left/},
          {{~r/handles a nodedown/, 2}, ~r/name server of right/}
        ] do
      could_not(drop(path, "without.exs", step), why)
    end

    # the kill comes from the node whose name server resolves
    could_not(
      change_step(
        path,
        "winner.exs",
        ~r/killed by an exit signal/,
        ":gnexit, :alice",
        ":gnexit, :bob"
      ),
      ~r/cannot arrive/
    )
  end

  @tag :full
  test "three nodes come apart: each report and request is a step" do
    path = script(partition(:not_separate))
    assert reproduced(path) =~ "alice: {:ok, true}"

    could_not(
      drop(path, "unsent.exs", {~r/report of a lost connection/, 4}),
      ~r/of the name server of c is on its way to [ab], and the trace has no such report/
    )

    # a request that the model has ignored must leave the connection
    could_not(
      change_step(path, "ignored.exs", ~r/request to disconnect/, "stays: false", "stays: true"),
      ~r/the ignored request to disconnect has ended the connection/
    )
  end

  @tag :full
  test "a report or request out of its place" do
    path = script(partition(:not_separate))

    could_not(
      drop(path, "last.exs", {~r/request to disconnect/, 2}),
      ~r/the nodes are connected as/
    )

    could_not(
      swap(path, "swapped.exs", {~r/handles a nodedown/, 2}, {~r/report of a lost/, 1}),
      ~r/the name server of [ab] lists the nodes/
    )

    could_not(
      move_before(
        path,
        "early.exs",
        ~r/request to disconnect/,
        {~r/report of a lost connection/, 2}
      ),
      ~r/is ahead of it on the connection|cannot arrive/
    )
  end

  @tag :full
  test "three nodes come apart and join again, one after the other" do
    path =
      script(%{
        name: "shared_rejoin",
        files: [@file_, "test/fixtures/three_nodes.ex"],
        clock: :quiet,
        bounds: %{max_int: 4001, max_timer_fires: 2},
        nodes: [a: [:alice], b: [:bob], c: [:carol]],
        clients: [
          alice: {@fix, :rejoins, [{:pid, :bob}, {:pid, :carol}]},
          bob: {Fix.ThreeNodes, :idle, [{:pid, :alice}, {:pid, :carol}]},
          carol: {Fix.ThreeNodes, :idle, [{:pid, :alice}, {:pid, :bob}]}
        ],
        keep_alive: [:alice, :bob, :carol],
        connect_all: true,
        finally: [{@fix, :not_joined}]
      })

    assert reproduced(path) =~ "alice: {:ok, {[], true}}"

    # (the third node learns of the new one from the second)
    applies = ~r/applies the exchanged names/
    could_not(drop(path, "second.exs", {applies, 4}), ~r/the nodes are connected as/)

    # the last step of the trace: the name servers are looked at at the end
    could_not(
      drop(path, "third.exs", {applies, 5}),
      ~r/step the end: the name server of c lists the nodes/
    )
  end

  test "orders that name servers cannot have get no script" do
    # a report of c is handled before the end of the connection, which a
    # has in its mailbox since the cut
    {r, scenario} = counterexample(partition(:separate))

    assert_raise ArgumentError,
                 ~r/step \d+: the report of c .* comes to the name server of a, which has the end of its connection to b in its mailbox since step 1/,
                 fn -> Replay.script(r, scenario) end
  end

  @tag :full
  test "a registration behind a report on the connection gets no script" do
    {r, scenario} =
      counterexample(
        three("shared_read", @file_, {@fix, [:tells, :idle, :reads]}, {@fix, :not_read})
        |> Map.put(:files, [@file_, "test/fixtures/three_nodes.ex"])
      )

    assert_raise ArgumentError,
                 ~r/the report of a .* is on the connection from a to c since step \d+, ahead of what the name servers send each other/,
                 fn -> Replay.script(r, scenario) end
  end
end
