defmodule GlaPlus.Step156GlobalReplayTest do
  use ExUnit.Case, async: false
  alias GlaPlus.Replay
  import GlaPlus.ReplayRuns

  @moduletag :tlc
  @moduletag :capture_log
  @moduletag timeout: timeout(240_000)
  @fix Fix.GlobalReplay
  @file_ "test/fixtures/global_replay.ex"

  setup_all :start_searches

  defp counterexample(opts), do: replay_case(__MODULE__, opts)

  defp script(opts), do: replay_script(__MODULE__, opts)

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

  defp conflict, do: script(conflict_scenario())

  defp conflict_scenario do
    %{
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
    }
  end

  @tag :full
  test "both owners register before the exchange, then the default resolver kills one" do
    path = conflict()
    assert reproduced(path) =~ "spawned1: {:exit, :killed}"

    # the exchange before the second registration
    could_not(
      move_before(path, "early.exs", ~r/exchange registrations/, ~r/\[bob\] gn_register/),
      ~r/the name server .*missing a change of names/
    )

    # no step of a name server at all
    none =
      Enum.reduce(1..6, path, fn i, path ->
        drop(path, "none_#{i}.exs", ~r/a name server handles|the name servers? (on|exchange)/)
      end)

    could_not(none, ~r/the name server of left is held before the end of the connection/)
  end

  @tag :full
  test "each step of the exchange is needed, and in its place" do
    path = conflict()

    missing_steps(path, [
      {{~r/exchange registrations/, 1}, ~r/cannot arrive|kills/},
      {{~r/exchange registrations/, 2}, ~r/no exchange of names has come so far/},
      {{~r/applies the exchanged/, 1}, ~r/the name server of left|still locked/},
      {{~r/applies the exchanged/, 2}, ~r/global names|the name server of (left|right)/},
      {{~r/release their lock/, 1}, ~r/still has the lock of :global/},
      {{~r/handles a nodedown/, 1}, ~r/name server of left/},
      {{~r/handles a nodedown/, 2}, ~r/name server of right/}
    ])

    # the lock is not released before all is applied
    could_not(
      move_before(path, "unlock.exs", ~r/release their lock/, {~r/applies the exchanged/, 1}),
      ~r/no exchange of names has come so far|the name server of left|still locked/
    )

    # the kill comes from the node whose name server resolves
    could_not(
      change_step(
        path,
        "winner.exs",
        ~r/killed by an exit signal/,
        ":gnexit, :alice",
        ":gnexit, :bob"
      ),
      ~r/cannot arrive: bob is not on left/
    )
  end

  @tag :full
  test "three nodes come apart: each report and request is a step" do
    path = script(partition(:not_separate))
    assert reproduced(path) =~ "alice: {:ok, true}"

    could_not(
      drop(path, "unsent.exs", {~r/report of a lost connection/, 4}),
      ~r/of the name server of c is on its way to [ab], and the trace has no such report on this unchanged connection/
    )

    # a request that the model has ignored must leave the connection
    could_not(
      change_step(path, "ignored.exs", ~r/request to disconnect/, "stays: false", "stays: true"),
      ~r/the ignored request to disconnect has ended the connection/
    )
  end

  @tag :full
  test "a nodedown with permission can still change the name server's tables" do
    path = script(partition(:not_separate))
    assert File.read!(path) =~ "quiet: ["

    # Slow the real server between taking a pass and clearing gn_at.
    # The controller must still wait for the update on both ends.
    clear = ":ets.delete(:gla_gates, :gn_at)"
    delay = "if match?({:nodedown, _}, class), do: Process.sleep(100)"
    delayed = change(path, "slow_down.exs", clear, delay <> "\n      " <> clear)
    wait = "let(s, site, class, done, soon())"
    check = ~S[if ask(s, site, :held) == class, do: cannot(s, "the pass was overlooked")]
    checked = change(delayed, "checked.exs", wait, check <> "\n    " <> wait)
    assert reproduced(checked) =~ "alice: {:ok, true}"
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

    could_not(
      drop(path, "second.exs", {applies, 4}),
      ~r/the name server of b lists the nodes .*This step cannot change that list/
    )

    could_not(
      drop(path, "third.exs", {applies, 5}),
      ~r/the name server of (c lists the nodes|[abc] is still locked)/
    )

    # (the lock on a third node goes with the news of the names: here the
    # step is one that the script has not taken)
    could_not(
      drop(path, "locked.exs", {~r/release their lock/, 2}),
      ~r/has not ended|has the lock/
    )
  end

  # The nodedown comes from a server's own node, the report from another
  # one: the script keeps the nodedown back until the trace has it.
  test "a report comes before the end of the server's own connection" do
    path = script(partition(:separate))
    assert File.read!(path) =~ "overtakes: [a: :b]"
    reproduced(path)

    could_not(
      move_before(
        path,
        "in_order.exs",
        {~r/handles a nodedown/, 2},
        {~r/report of a lost connection/, 1}
      ),
      ~r/name server of c lists the nodes .*This step cannot change that list/
    )

    # (not kept back, it is ahead of the report)
    could_not(
      change(path, "not_kept.exs", "late: [a: :b]", "late: []"),
      ~r/has the end of the connection to b before it/
    )
  end

  # Step 96 already checks the shortest deadlock and its refusal.
  # Exercise the same refusal on a longer trace here.
  @tag :full
  test "a request of a process before the end of a connection gets no script" do
    {r, scenario} =
      counterexample(
        three(
          "shared_waits",
          "test/fixtures/three_nodes.ex",
          {Fix.ThreeNodes, [:global_rejoin, :idle, :global_third]},
          {Fix.ThreeNodes, :separate}
        )
        |> Map.delete(:finally)
        |> Map.put(:checks, [])
        |> Map.put(:search, {:random, runs: 4_000, depth: 250, seed: 2})
      )

    assert r.property == "Deadlock"
    refused_behind_nodedown(r, scenario)
  end

  # (the state of such a step, made from another one)
  @tag :full
  test "names that come without the lock of their exchange get no script" do
    {r, scenario} = counterexample(conflict_scenario())

    states =
      for state <- :erlang.binary_to_term(r.states) do
        case state.vars["last"] do
          {:rec, %{"act" => "gn_apply"}} ->
            {:rec, sys} = state.vars["sys"]
            put_in(state.vars["sys"], {:rec, %{sys | "gnLate" => {:set, [:one]}}})

          _ ->
            state
        end
      end

    assert_raise ArgumentError, ~r/by a lock that the trace does not show/, fn ->
      Replay.script(%{r | states: :erlang.term_to_binary(states)}, scenario)
    end
  end

  defp starts(name, {alice, bob}, value, more \\ %{}) do
    Map.merge(
      %{
        name: "shared_start_#{name}",
        files: ["test/fixtures/global_races.ex", @file_],
        nodes: [left: [:alice], right: [:bob]],
        clients: [
          alice: {Fix.GlobalRaces, alice, [{:pid, :bob}]},
          bob: {Fix.GlobalRaces, bob, [{:pid, :alice}]}
        ],
        keep_alive: [:alice, :bob],
        bounds: %{max_spawns: 2},
        finally: [{@fix, :ends_not, [:alice, value]}]
      },
      more
    )
  end

  # The new process registers itself on one node after the other, before
  # its init/1: here alice looks when her node does not have the name yet.
  test "a server started under a global name registers step by step" do
    path = script(starts("server", {:asked, :starts_server}, false))
    assert reproduced(path) =~ "alice: {:ok, false}"

    changes = ~r/the name server processes a registration change/

    could_not(
      move_before(path, "sooner.exs", {changes, 2}, ~r/\[alice\] receive takes :go/),
      ~r/gn_lookup|the name server of left|has no answer from :global/
    )
  end

  @tag :full
  test "a changed start under a global name" do
    path = script(starts("server", {:asked, :starts_server}, false))
    changes = ~r/the name server processes a registration change/

    could_not(
      drop(path, "one_less.exs", {changes, 2}),
      ~r/the name server of left|has no answer from :global/
    )

    could_not(
      drop(path, "unasked.exs", ~r/\[spawned2\] gn_register/),
      ~r/has not asked for a change of names/
    )

    dir =
      changed_program(
        path,
        "test/fixtures/global_races.ex",
        "GenServer.start(Fix.GlobalRaces.Srv, :ok, name: {:global, :n})",
        "GenServer.start(Fix.GlobalRaces.Srv, :ok, name: {:global, :m})"
      )

    File.cp!(@file_, Path.join(dir, @file_))

    could_not(path, ~r/spawned2, gn_register/, dir)
  end

  @tag :full
  test "a gen_statem under a global name" do
    path = script(starts("statem", {:asked, :starts_statem}, false))
    assert reproduced(path) =~ "alice: {:ok, false}"
    could_not(change(path, "wrong.exs", "answer: :undefined", "answer: :other"), ~r/gn_lookup/)
  end

  @tag :full
  test "a start that finds the global name taken" do
    path = script(starts("taken", {:races, :races}, {:theirs, true}))
    assert reproduced(path) =~ "alice: {:ok, {:theirs, true}}"

    could_not(
      drop(path, "no_start.exs", ~r/\[alice\] start\(/),
      ~r/alice/
    )
  end

  @tag :full
  test "a start whose init/1 gives no server removes the global name" do
    path =
      script(
        starts("refused", {:looks, :refuses}, {true, false}, %{expect_exit: [spawned1: :no]})
      )

    assert reproduced(path) =~ "alice: {:ok, {true, false}}"
    could_not(drop(path, "kept.exs", ~r/\] gn_remove/), ~r/the name server|has not asked/)
  end

  defp kept(name, {mod, alice}, {to, carol}, value, more \\ %{}) do
    three(
      "shared_kept_#{name}",
      "test/fixtures/global_races.ex",
      {mod, [alice, :idle, carol]},
      {@fix, :ends_not, [:carol, value]}
    )
    |> Map.merge(%{files: files(), bounds: %{max_spawns: 1}})
    |> put_in([:clients, :carol], {to, carol, [{:pid, :alice}, {:pid, :bob}]})
    |> Map.merge(more)
  end

  defp files, do: ["test/fixtures/global_races.ex", @file_, "test/fixtures/three_nodes.ex"]

  # A process of a links to one of c, and c's name server asks a to
  # disconnect: the request to link is ahead of the end of the connection.
  test "what was sent before a requested disconnect arrives" do
    path =
      script(kept("link", {@fix, :linked}, {Fix.GlobalRaces, :traps}, :noconnection))

    want = "kept: %{do: :arrive, want: {:linkreq, :spawned1, :carol}"
    assert File.read!(path) =~ want
    assert reproduced(path) =~ "a crash of spawned1"

    could_not(
      change(path, "other.exs", want, String.replace(want, ":spawned1", ":alice")),
      ~r/it is not on its way in the trace/
    )
  end

  # On the same connection, what the name servers send comes behind it.
  @tag :full
  test "a message that a report of the name servers overtakes gets no script" do
    {r, scenario} =
      counterexample(kept("late", {@fix, :tells_late}, {@fix, :told_late}, {[], false, true}))

    assert_raise ArgumentError,
                 ~r/the message of alice to carol is on the connection from a to c since step \d+, ahead of what the name servers send/,
                 fn -> Replay.script(r, scenario) end
  end

  # The process has ended before the connection does. Its DOWN is there
  # or not: as the trace says.
  @tag :full
  test "a DOWN that is ahead of a requested disconnect, or overtaken by it" do
    watch = fn value ->
      script(
        kept(
          "watch_#{value}",
          {Fix.GlobalRaces, :ends_watched},
          {Fix.GlobalRaces, :hears_end},
          value,
          %{expect_exit: [spawned1: :bye]}
        )
      )
    end

    assert reproduced(watch.(:bye)) =~ "carol: {:ok, :bye}"

    path = watch.(:noconnection)
    assert reproduced(path) =~ "carol: {:ok, :noconnection}"

    not_reproduced(change(path, "end.exs", "carol: {:ok, :noconnection}", "carol: {:ok, :bye}"))
  end

  @tag :full
  test "a registration behind a report on the connection gets no script" do
    # No spawn or custom resolver: the three clients are all the
    # processes. Leave the unused spare pids out of every TLC state.
    {r, scenario} =
      counterexample(
        three("shared_read", @file_, {@fix, [:tells, :idle, :reads]}, {@fix, :not_read})
        |> Map.put(:files, [@file_, "test/fixtures/three_nodes.ex"])
        |> Map.put(:bounds, %{max_spawns: 0})
      )

    assert r.property == "Fix.GlobalReplay.not_read/1"

    assert_raise ArgumentError,
                 ~r/the report of a .* is on the connection from a to c since step \d+, ahead of what the name servers send each other/,
                 fn -> Replay.script(r, scenario) end
  end
end
