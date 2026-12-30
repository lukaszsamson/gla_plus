defmodule GlaPlus.Step96ThreeNodesTest do
  @moduledoc """
  Three nodes with a link between every two of them that can be there or
  not, in the model and on three real nodes (`GlaPlus.ThreeNodes`, which
  by default starts them with `-connect_all false`): what the nodes show has to be
  one of the model's outcomes, and where the model has one outcome it is
  the one written here.

    * messages around a ring of three processes; `Node.list/0`;
    * `:net_kernel.monitor_nodes/1`: a link that goes and comes back is
      news for the subscribers of its two nodes, not for the third's;
      either side can make it again, and so does a message; a node that left both others comes
      back to them in either order;
    * a partition that is not transitive (a - b and b - c, no a - c):
      with `auto_connect: false` what a sends to c is lost, b relays;
      a monitor, a link and `Node.monitor/2` over the missing link end
      with `:noconnection` and `:nodedown`;
    * a link that goes ends the monitors and links over it and no others;
    * `:pg`: a scope has the members of the nodes it is connected to.
    * `:global`: local and shared names, lock rollback and transactions.

  The checks use the default bounds of `GlaPlus.Scenario` (mailboxes of
  4 messages, no timer). The name-conflict check stops at a deadlock
  without collecting all the finishing runs.

  A stop request to a remote process that never answers gives a deadlock.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, ModelBatch, ModelCase, RealRuns, ThreeNodes, TwoNodes}

  @moduletag :tlc
  @moduletag timeout: 1_800_000
  @trials 3
  @line [{:a, :b}, {:b, :c}]
  # (a slow machine is not a deadlock: only a run that waits this long is)
  @slow [connect_all: true, where: true, limit_ms: 60_000]

  setup_all do
    dir =
      Path.join(
        System.tmp_dir!(),
        "gla_three_nodes_#{System.pid()}_#{System.unique_integer([:positive])}"
      )

    :ok = ThreeNodes.compile(dir, ["test/fixtures/late_nodedown.ex"])
    :ok = ModelCase.write_fixture(dir, "test/fixtures/three_nodes.ex")
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir, waits: ModelBatch.new()}
  end

  defp scenario(name, [fa, fb, fc], opts) do
    Map.merge(
      %{
        name: "three_nodes_" <> name,
        files: ["test/fixtures/three_nodes.ex"],
        nodes: [a: [:alice], b: [:bob], c: [:carol]],
        clients: [
          alice: {Fix.ThreeNodes, fa, [{:pid, :bob}, {:pid, :carol}]},
          bob: {Fix.ThreeNodes, fb, [{:pid, :alice}, {:pid, :carol}]},
          carol: {Fix.ThreeNodes, fc, [{:pid, :alice}, {:pid, :bob}]}
        ],
        keep_alive: [:alice, :bob, :carol],
        checks: [:one_outcome]
      },
      Map.new(opts)
    )
  end

  # The peers load the fixture compiled by setup_all. They can run
  # while TLC searches, still one fresh cluster at a time.
  defp compare(dir, name, funs, opts) do
    check = Task.async(fn -> Check.run(scenario(name, funs, opts)) end)

    seen =
      for _ <- 1..@trials, do: RealRuns.three(dir, Fix.ThreeNodes, funs, [where: true] ++ opts)

    r = Task.await(check, :infinity)

    assert r.kind == :pass or {r.kind, r.property} == {:counterexample, "one_outcome"},
           Check.format(r)

    results = for t <- r.terminals, do: TwoNodes.norm({t.alice, t.bob, t.carol})
    {results, seen}
  end

  # {name, the functions of a, b and c, options of the scenario and of
  # the nodes, the one outcome}
  for {name, funs, opts, expected} <- [
        {"global_local", [:global_owner, :global_lookup, :global_lookup], [],
         {:ok, {false, :yes}, {false, :yes}}},
        {"global_shared", [:global_owner, :global_lookup, :global_lookup], [connect_all: true],
         {:ok, {true, :no}, {true, :no}}},
        {"global_trans", [:global_trans, :global_try, :global_try], [], {:ok, false, false}},
        {"global_rollback", [:global_rollback, :global_hold, :idle], [], {true, :ok, :ok}},
        {"global_apart", [:global_apart, :idle, :idle], [links: @line, auto_connect: false],
         {[:b], :ok, :ok}},
        {"global_keep", [:global_keep, :idle, :global_try], [], {:ok, :ok, false}},
        {"ring", [:ring_a, :ring_b, :ring_c], [], {[:c, :b, :a], :passed, :passed}},
        {"peers", [:peers, :peers, :peers], [], {[:b, :c], [:a, :c], [:a, :b]}},
        {"peers_line", [:peers, :peers, :peers], [links: @line], {[:b], [:a, :c], [:b]}},
        {"news_a_heals", [:breaker_heals, :bystander, :watcher], [],
         {{:c, [:b], :c, [:b, :c]}, {:nothing, [:a, :c]}, {:a, :a}}},
        {"news_c_heals", [:breaker_waits, :bystander, :watcher_heals], [],
         {{:c, :c, [:b, :c]}, {:nothing, [:a, :c]}, {:a, :a}}},
        {"news_a_sends", [:breaker_sends, :bystander, :watcher_hears], [],
         {{:c, :c, [:b, :c]}, {:nothing, [:a, :c]}, {:a, :a, :again}}},
        {"hermit_a_first", [:neighbour_a, :hermit_a_first, :neighbour_c], [],
         {{:b, :b, [:b, :c]}, {[:a, :c], [], :a, [:a], :c, [:a, :c]}, {:b, :b, [:a, :b]}}},
        {"hermit_c_first", [:neighbour_a, :hermit_c_first, :neighbour_c], [],
         {{:b, :b, [:b, :c]}, {[:a, :c], [], :c, [:c], :a, [:a, :c]}, {:b, :b, [:a, :b]}}},
        {"relay", [:far_a, :relay, :far_c], [links: @line, auto_connect: false],
         {{:noconnection, :answer_by_b, [:b]}, [:a, :c], {:by_b, :nothing, [:b]}}},
        {"apart", [:apart_a, :apart_b, :apart_c], [links: @line, auto_connect: false],
         {{:noconnection, {true, :noconnection}, :noconnection, :c, [:b], [:b, :c]}, [:a, :c],
          :found}},
        {"cut", [:cut_a, :cut_b, :cut_c], [],
         {{:noconnection, :noconnection, :c, :nothing, [:b]}, [:a, :c],
          {:noconnection, :noconnection, [:b]}}},
        {"link_dead", [:link_dead_a, :idle, :link_dead_c], [bounds: %{max_spawns: 1}],
         {:noproc, :ok, :sent}},
        {"pg", [:pg_a, :pg_b, :pg_c], [], {:all, true, true}},
        {"pg_line", [:pg_far_a, :pg_far_b, :pg_far_c], [links: @line, auto_connect: false],
         {true, :both, :both}}
      ] do
    if name not in ["global_shared", "apart"], do: @tag(:full)

    test "#{name}: one outcome in the model, and three nodes show it", %{dir: dir} do
      opts = unquote(Macro.escape(opts))
      expected = unquote(Macro.escape(expected))
      wrapped = expected |> Tuple.to_list() |> Enum.map(&{:ok, &1}) |> List.to_tuple()

      {results, seen} = compare(dir, unquote(name), unquote(funs), opts)
      assert results == [wrapped]
      RealRuns.among(seen, results)
    end
  end

  test "a caller can have both remote lock requests outstanding" do
    r =
      Check.run(
        scenario("global_calls", [:global_apart, :idle, :idle],
          props: "test/fixtures/global_calls.tla",
          invariants: ["SerialLocks"],
          checks: []
        )
      )

    assert r.kind == :counterexample and r.property == "SerialLocks", Check.format(r)
  end

  @tag :full
  test "a refused lock rolls back the third node only if the refusal gets through", %{dir: dir} do
    funs = [:global_lost, :global_cut_holder, :idle]
    {results, seen} = compare(dir, "global_lost", funs, [])

    assert Enum.sort(results) == [
             {{:ok, {false, true}}, {:ok, :ok}, {:ok, :ok}},
             {{:ok, {true, false}}, {:ok, :ok}, {:ok, :ok}}
           ]

    RealRuns.among(seen, results)
  end

  @tag :full
  test "only one of three simultaneous registrations can succeed", %{dir: dir} do
    funs = [:global_name, :global_name, :global_name]
    opts = [connect_all: true]
    {results, seen} = compare(dir, "global_race", funs, opts)
    yes = {:ok, :yes}
    no = {:ok, :no}
    assert Enum.sort(Enum.uniq(results)) == [{no, no, yes}, {no, yes, no}, {yes, no, no}]

    RealRuns.among(seen, results)
  end

  @tag :full
  test "one or both remaining connections go after a shared mesh splits", %{dir: dir} do
    r =
      Check.run(
        scenario("global_partition", [:global_cut, :idle, :idle],
          connect_all: true,
          finally: [{Fix.ThreeNodes, :partitioned}],
          cover_finally: [
            split: {Fix.ThreeNodes, :separate},
            keep_a: {Fix.ThreeNodes, :with_a},
            keep_b: {Fix.ThreeNodes, :with_b}
          ]
        )
      )

    assert r.kind == :pass and r.exhaustive, Check.format(r)

    # the links that three real nodes have left are one of these ends
    for _ <- 1..@trials, do: assert(links_left(dir) in [[], [{:a, :c}], [{:b, :c}]])
  end

  # Each node looks at its links until both ends of each say that it is there
  # and one is left at most, for a second. A link that only one end has, or a
  # mesh that does not split, is a run that does not finish: nothing in the
  # model, a failure.
  defp links_left(dir) do
    for file <- Path.wildcard(Path.join(dir, "links_of_*")), do: File.rm!(file)
    funs = [:global_cut_links, :links_after, :links_after]

    case RealRuns.three(dir, Fix.ThreeNodes, funs, connect_all: true, where: true) do
      {{:ok, a}, {:ok, b}, {:ok, c}} ->
        seen = [a: a, b: b, c: c]
        links = for {n, to} <- seen, m <- to, do: {n, m}

        assert Enum.all?(links, fn {n, m} -> n in seen[m] end),
               "the nodes do not agree on their links: #{inspect(seen)}"

        for {n, m} <- links, n < m, do: {n, m}

      other ->
        saw =
          for file <- Path.wildcard(Path.join(dir, "links_of_*")),
              do: "#{Path.basename(file)}: #{inspect(:erlang.binary_to_term(File.read!(file)))}"

        flunk("""
        the nodes were not done: #{inspect(other, limit: :infinity)}
        what each was connected to when it looked last:
          #{Enum.join(saw, "\n  ")}
        """)
    end
  end

  # control: the mesh does not always split entirely
  test "a property that expects three isolated nodes fails" do
    r =
      Check.run(
        scenario("global_partition_all", [:global_cut, :idle, :idle],
          connect_all: true,
          checks: [],
          finally: [{Fix.ThreeNodes, :separate}]
        )
      )

    assert r.kind == :counterexample, Check.format(r)
    assert r.property == "Fix.ThreeNodes.separate/1"
  end

  @tag :full
  test "the third node hears of the extra disconnect", %{dir: dir} do
    funs = [:global_break, :idle, :global_watch]
    opts = [connect_all: true]
    {results, seen} = compare(dir, "global_watch", funs, opts)

    assert Enum.sort(Enum.uniq(results)) == [
             {{:ok, true}, {:ok, :ok}, {:ok, :a}},
             {{:ok, true}, {:ok, :ok}, {:ok, :b}}
           ]

    RealRuns.among(seen, results)
  end

  # Does a random search find a run that ends with these results? (Each
  # search stops at the first run that does, or that waits for ever: the
  # next one has another seed.)
  defp ends_with?(name, funs, results) do
    Enum.any?(1..10, fn seed ->
      r =
        Check.run(
          scenario(name, funs,
            connect_all: true,
            checks: [],
            finally: [{Fix.ThreeNodes, :not_end, results}],
            search: {:random, runs: 40_000, depth: 250, seed: seed}
          )
        )

      assert r.kind == :counterexample or r.kind == :no_violation_found, Check.format(r)
      r.kind == :counterexample and r.property =~ "not_end"
    end)
  end

  defp source(line) do
    "test/fixtures/three_nodes.ex" |> File.read!() |> String.split("\n") |> Enum.at(line - 1)
  end

  # Where the second and the third process wait in the deadlock `r`:
  # `{:receive, line}` or `{:sync, line}`. (The line of a receive is that
  # of the expression before it, in a trace and on the BEAM. The step of a
  # sync/0 has the line of the library: it is the line after the step
  # before it, Node.connect/1.)
  defp model_wait(r) do
    [bob, carol] = model_wait(r, ["bob", "carol"])
    {bob, carol}
  end

  defp model_wait(r, procs) do
    assert r.kind == :counterexample and r.property == "Deadlock", Check.format(r)

    for proc <- procs do
      # (the steps of its node's name server are not its own)
      own = for %{proc: ^proc, loc: loc} = step when loc != "" <- r.trace, do: step

      lines =
        for %{loc: "test/fixtures/three_nodes.ex:" <> line} <- own, do: String.to_integer(line)

      case List.last(own).text do
        "waits in receive" -> {:receive, List.last(lines)}
        "gn_sync()" -> {:sync, List.last(lines) + 1}
      end
    end
  end

  # Both tests look for the same waits with the same seeds. Only the
  # model searches are shared. Each test still runs its own real nodes.
  defp model_waits(table, funs, n) do
    ModelBatch.fetch(table, {funs, n}, fn -> search_waits(funs, n) end)
  end

  # The first `n` different ones that random searches find, in order.
  # (Each search is about a second and stops at its first violation.)
  defp search_waits(funs, n) do
    Enum.reduce_while(1..60, [], fn seed, waits ->
      r =
        Check.run(
          scenario("global_heal_waits", funs,
            connect_all: true,
            checks: [],
            finally: [{Fix.ThreeNodes, :healed}],
            search: {:random, runs: 40_000, depth: 250, seed: seed}
          )
        )

      waits = if r.property == "Deadlock", do: Enum.uniq([model_wait(r) | waits]), else: waits
      if length(waits) == n, do: {:halt, waits}, else: {:cont, waits}
    end)
    |> Enum.sort()
  end

  # The same for the frames of a real process that is in `fun`. sync/0
  # calls the name server as its last act and has no frame; the line of
  # its caller is in the test's own file and has no other call.
  defp real_wait(frames, fun) do
    case frames do
      [{Fix.ThreeNodes, ^fun, 2, line} | _] ->
        {:receive, line}

      [{:gen, :do_call, 4, _}, {:gen_server, :call, 3, _}, {Fix.ThreeNodes, ^fun, 2, line} | _] ->
        {:sync, line}

      other ->
        {:elsewhere, other}
    end
  end

  # The challenger's name server can hear of the first cut after the
  # name is gone. The registration then replaces the name on the
  # incumbent's node and the conflict the challenger waits for never
  # comes (as with two nodes, test/step81_plan_test.exs): the check ends
  # with a run that waits for ever. Real nodes show it when that
  # nodedown is late (late_challenger/2 makes it so, and
  # lets the challenger go when it is stuck). All the ends of the runs
  # that finish are too many states (more than four million after 25
  # minutes): a random search finds the one that real nodes have.
  # (68,673 states and the searches; two nodes, untagged, in step 81)
  @tag :full
  test "the winner of a name conflict reaches the third node on rejoining", %{
    dir: dir,
    waits: table
  } do
    funs = [:global_incumbent, :global_challenger, :global_witness]

    r =
      Check.run(
        scenario("global_heal", funs,
          connect_all: true,
          checks: [],
          finally: [{Fix.ThreeNodes, :healed}]
        )
      )

    assert r.kind == :counterexample and r.property == "Deadlock", Check.format(r)
    assert ends_with?("global_heal_end", funs, [:ok, true, true])

    # The runs of the model that wait for ever: the third process waits for
    # its message, the second in one of three places. The breadth-first
    # search stops at the receive (no conflict comes); random searches
    # find that and both calls of sync/0, the one after the connection to
    # the incumbent and the one after the connection to the third node.
    search = Task.async(fn -> model_waits(table, funs, 3) end)

    seen =
      for _ <- 1..@trials,
          do: RealRuns.three(dir, Fix.ThreeNodes, funs, @slow)

    waits = Task.await(search, :infinity)
    assert model_wait(r) in waits
    assert [{{:receive, _}, third}, {{:sync, one}, third}, {{:sync, two}, third}] = waits
    assert {:receive, _} = third
    assert one < two
    for line <- [one, two], do: assert(source(line) =~ ":ok = :global.sync()")

    for result <- Enum.uniq(seen), do: assert_heals(result, waits)
  end

  # A run of real nodes that heal is one of the model's. Under load one in
  # some dozens ends with the third node not yet told. In one that does not
  # finish the two processes wait where a deadlock of the model has them,
  # at the same lines.
  defp assert_heals(result, waits) do
    case result do
      {{:ok, :ok}, {:ok, true}, {:ok, true}} ->
        :ok

      {{:ok, a}, {:ok, b}, {:ok, c}} ->
        funs = [:global_incumbent, :global_challenger, :global_witness]

        assert ends_with?("global_heal_other", funs, [a, b, c]),
               "not in the model: #{inspect(result)}"

      {:not_finished, {{:ok, :ok}, :none, :none}, %{b: bob, c: carol}} ->
        assert {real_wait(bob, :global_challenger), real_wait(carol, :global_witness)} in waits

      other ->
        flunk("real nodes ended with #{inspect(other)}")
    end
  end

  @tag :full
  test "real nodes: the challenger can replace the name without a conflict", %{
    dir: dir,
    waits: table
  } do
    funs = [:global_incumbent, :late_challenger, :global_witness]
    held = fn -> RealRuns.three(dir, Fix.ThreeNodes, funs, @slow) end
    run = fn -> RealRuns.counted(held, "a nodedown after the registrar's question", 3) end

    # (stuck: the challenger waits for the conflict and both nodes have it
    # under the name. It is let go then, and the third node has not the
    # incumbent)
    stuck = {{:ok, :ok}, {:ok, {:stuck, false}}, {:ok, false}}
    # (at most 8 runs: one that does not finish takes a minute)
    seen = RealRuns.shows(run, stuck, fn _ -> true end, 8)

    # (the conflict came, or the run waits elsewhere: as without the helper)
    for other <- Enum.uniq(seen) -- [stuck] do
      case other do
        {alice, {:ok, {:finished, bob}}, carol} -> assert_heals({alice, {:ok, bob}, carol}, [])
        _ -> assert_heals(other, model_waits(table, heal(), 3))
      end
    end
  end

  defp heal, do: [:global_incumbent, :global_challenger, :global_witness]

  # The same run, and nobody lets the challenger go: it waits in the
  # receive for the conflict, one of the model's deadlocks. This is what
  # the test "the winner of a name conflict ..." does with a run of real
  # nodes that does not finish, which it seldom has.
  @tag :full
  test "real nodes: the challenger waits where a deadlock of the model has it", %{
    dir: dir,
    waits: table
  } do
    funs = [:global_incumbent, :kept_challenger, :global_witness]
    search = Task.async(fn -> model_waits(table, heal(), 3) end)

    # (a run in which the conflict comes finishes, and is one of the model's
    # like any other run before the one that is looked for)
    opts = [connect_all: true, where: true, limit_ms: 30_000]

    {wait, seen} =
      Enum.reduce_while(1..8, {nil, []}, fn _, {_, seen} ->
        held = fn -> RealRuns.three(dir, Fix.ThreeNodes, funs, opts) end
        run = RealRuns.counted(held, "a nodedown after the registrar's question", 3)

        with {:not_finished, {{:ok, :ok}, :none, :none}, %{b: bob, c: carol}} <- run,
             {{:receive, _}, {:receive, _}} = wait <-
               {real_wait(bob, :global_challenger), real_wait(carol, :global_witness)} do
          {:halt, {wait, seen}}
        else
          _ -> {:cont, {nil, [run | seen]}}
        end
      end)

    waits = Task.await(search, :infinity)
    for other <- Enum.uniq(seen), do: assert_heals(other, waits)
    assert wait, "no run waits for the conflict: #{inspect(seen, limit: :infinity)}"
    assert wait in waits
  end

  # After the cut and the new connection the two name servers can each
  # remove the other for a report of the first cut and ignore the
  # other's request to disconnect: the connection stays, no names are
  # exchanged over it and sync/0 does not return (on real nodes with
  # slow name servers: test/step155_global_races_test.exs, "two nodes can
  # stay connected without exchanging names"). The check ends with that
  # run.
  #
  # The runs that finish: `{known, linked}`, whether the rejoining node
  # has the third node's name and is connected to it. The third node is
  # told of the cut by both sides. It leaves both (`{false, false}`,
  # what real nodes nearly always show) or handles one report when it is
  # no longer connected to the other side and keeps this node
  # (`{true, true}`, one run of ten). The other two need a step between
  # the two reads or between a name and its connection: the name comes
  # from the second node before the connection to the third is made
  # (`{true, false}`), or that connection is there again before the
  # names are exchanged over it (`{false, true}`).
  @rejoin [:global_rejoin, :idle, :global_third]
  @usual [ok: {false, false}, ok: {true, true}]
  @rare [ok: {false, true}, ok: {true, false}]

  @tag :full
  test "the rejoining node can wait in sync forever" do
    scenario = scenario("global_pair_wait", @rejoin, connect_all: true, checks: [])
    r = Check.run(scenario)
    assert r.kind == :counterexample and r.property == "Deadlock", Check.format(r)
    GlaPlus.ReplayRuns.refused_behind_nodedown(r, scenario)
  end

  # (the same without the breadth-first search)
  @tag :full
  test "a random search finds that wait as well" do
    assert [{:sync, line}] = model_wait(rejoin_waits(), ["alice"])
    assert source(line) =~ ":ok = :global.sync()"
  end

  defp rejoin_waits do
    Check.run(
      scenario("global_pair_wait_random", @rejoin,
        connect_all: true,
        checks: [],
        search: {:random, runs: 40_000, depth: 250, seed: 1}
      )
    )
  end

  # (A random search for each end. The two values are booleans, so these
  # four are all there can be, and each search shows that one is
  # reachable. The exhaustive search that collected them no longer ends:
  # it was stopped after 1,500 s.)
  for {:ok, {known, linked}} = result <- @usual ++ @rare do
    if {known, linked} != {false, true}, do: @tag(:full)

    test "the rejoining node can end with name #{known} and link #{linked}" do
      {:ok, pair} = unquote(Macro.escape(result))

      assert ends_with?(
               "global_pair_#{unquote(known)}_#{unquote(linked)}",
               @rejoin,
               [pair, :ok, :ok]
             )
    end
  end

  # Every run is one of the model's, and one of the usual ends is there. This
  # test does not ask the model for the ends: that it has the four is what
  # the tests "the rejoining node can end with name ... and link ..." show
  # (one of them in the fast tier, three tagged :full). Whether it has the
  # wait in sync/0 at the line of a real run is asked here, when a run waits
  # (with the search of "a random search finds that wait as well", :full).
  test "three nodes show the usual ends of a rejoin", %{dir: dir} do
    run = fn ->
      case RealRuns.three(dir, Fix.ThreeNodes, @rejoin, connect_all: true, where: true) do
        {a, {:ok, :ok}, {:ok, :ok}} ->
          a

        {:not_finished, {:none, {:ok, :ok}, {:ok, :ok}}, %{a: frames}} ->
          {:waits, real_wait(frames, :global_rejoin)}

        other ->
          other
      end
    end

    seen = for _ <- 1..@trials, do: run.()

    seen =
      if Enum.any?(seen, &(&1 in @usual)),
        do: seen,
        else: seen ++ for(_ <- 1..5, do: run.())

    waits =
      if Enum.any?(seen, &match?({:waits, _}, &1)),
        do: for(wait <- model_wait(rejoin_waits(), ["alice"]), do: {:waits, wait}),
        else: []

    RealRuns.among(seen, @usual ++ @rare ++ waits)
    assert Enum.any?(seen, &(&1 in @usual)), "none of the usual ends: #{inspect(seen)}"
  end

  @tag :full
  test "a linked process that does not trap exits ends with the link", %{dir: dir} do
    funs = [:cut_plain_a, :cut_plain_b, :cut_plain_c]

    r =
      Check.run(scenario("cut_plain", funs, expect_exit: [alice: :noconnection]))

    assert r.kind == :pass, Check.format(r)
    ends = Enum.uniq(for t <- r.terminals, do: {t.bob, t.carol})
    assert ends == [{{:ok, {:noconnection, [:a, :c]}}, {:ok, :noconnection}}]

    for _ <- 1..@trials do
      assert {:not_awaited, bob, carol} =
               RealRuns.three(dir, Fix.ThreeNodes, funs, await: [:b, :c])

      assert {bob, carol} == hd(ends)
    end
  end

  test "the view of a property has the links" do
    src = """
    defmodule Fix.ThreeNodesView do
      def cut(_b, c), do: Node.disconnect(node(c))
      def links(view), do: view.links == [{:a, :b}, {:b, :c}] and not view.connected
    end
    """

    file =
      Path.join(
        System.tmp_dir!(),
        "gla_three_view_#{System.pid()}_#{System.unique_integer([:positive])}.ex"
      )

    File.write!(file, src)

    r =
      Check.run(%{
        name: "three_nodes_view",
        files: [file, "test/fixtures/three_nodes.ex"],
        nodes: [a: [:alice], b: [:bob], c: [:carol]],
        clients: [
          alice: {Fix.ThreeNodesView, :cut, [{:pid, :bob}, {:pid, :carol}]},
          bob: {Fix.ThreeNodes, :idle, [{:pid, :alice}, {:pid, :carol}]},
          carol: {Fix.ThreeNodes, :idle, [{:pid, :alice}, {:pid, :bob}]}
        ],
        finally: [{Fix.ThreeNodesView, :links}]
      })

    File.rm!(file)
    assert r.kind == :pass, Check.format(r)
  end

  @tag :full
  test "a stop request to a remote process that never answers waits forever", %{dir: dir} do
    r = Check.run(scenario("stop_request", [:stops, :idle, :idle], []))
    assert r.kind == :counterexample and r.property == "Deadlock", Check.format(r)

    # (three real nodes: the caller has no result when the harness gives
    # up, after about 30 s; the two others have theirs)
    assert {:not_finished, {:none, {:ok, :ok}, {:ok, :ok}}, %{a: alice} = where} =
             RealRuns.three(dir, Fix.ThreeNodes, [:stops, :idle, :idle], where: true)

    # (in the call of GenServer.stop/1; the function of the test made it
    # as its last act and has no frame)
    assert map_size(where) == 1
    assert [{:gen, :do_call, 4, _} | callers] = alice
    assert {:proc_lib, :stop, 3} in for({m, f, a, _} <- callers, do: {m, f, a})
    assert {GenServer, :stop, 3} in for({m, f, a, _} <- callers, do: {m, f, a})
  end

  describe "what is not modelled stops the check" do
    test "connect_all needs all three links at the start" do
      for opts <- [[links: @line], [auto_connect: false]] do
        assert_raise ArgumentError, ~r/connect_all: true/, fn ->
          scenario("not_all", [:idle, :idle, :idle], [connect_all: true] ++ opts)
          |> GlaPlus.Scenario.new()
        end
      end
    end

    test "sync needs name exchange" do
      r = Check.run(scenario("odd_global_sync", [:global_sync, :idle, :idle], []))
      assert r.kind == :unsupported and r.reason =~ "connect_all: false", Check.format(r)
    end

    @tag :full
    test ":global on two nodes that do not connect by themselves, or start apart" do
      for {opts, text} <- [
            {[auto_connect: false], "auto_connect: false"},
            {[links: []], "start without their link"}
          ] do
        r =
          Check.run(
            Map.merge(
              %{
                name: "three_nodes_odd_two",
                files: ["test/fixtures/three_nodes.ex"],
                nodes: [a: [:alice], b: [:bob]],
                clients: [
                  alice: {Fix.ThreeNodes, :global_name, [{:pid, :bob}, {:pid, :bob}]},
                  bob: {Fix.ThreeNodes, :idle, [{:pid, :alice}, {:pid, :alice}]}
                ]
              },
              Map.new(opts)
            )
          )

        assert r.kind == :unsupported and r.reason =~ text, Check.format(r)
      end
    end

    test "four nodes, a link to a node that is none, auto_connect on one node" do
      base = %{
        name: "three_nodes_bad",
        files: ["test/fixtures/three_nodes.ex"],
        clients: [
          alice: {Fix.ThreeNodes, :idle, [1, 2]},
          bob: {Fix.ThreeNodes, :idle, [1, 2]},
          carol: {Fix.ThreeNodes, :idle, [1, 2]},
          dave: {Fix.ThreeNodes, :idle, [1, 2]}
        ]
      }

      three = [a: [:alice, :dave], b: [:bob], c: [:carol]]

      for bad <- [
            [nodes: [a: [:alice], b: [:bob], c: [:carol], d: [:dave]]],
            [nodes: three, links: [{:a, :d}]],
            [nodes: three, links: [{:a, :a}]],
            [auto_connect: false]
          ] do
        assert_raise ArgumentError, fn -> Check.run(Map.merge(base, Map.new(bad))) end
      end
    end
  end
end
