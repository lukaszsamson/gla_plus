defmodule GlaPlus.Step155GlobalRacesTest do
  @moduledoc """
  `:global` between the end of a connection and the exchange of names
  over the next one, in the model and on real nodes
  (test/fixtures/global_races.ex). What the nodes show has to be one of
  the model's ends.

    * A registration does not wait for the exchange of names that a new
      connection starts (the name servers wait 200 ms and more before
      they lock). Both sides of a cut can so have a name, and the
      exchange then ends the process of one of them.
    * The name server of each node handles the end of a connection at
      its own moment: its nodedown, the report of the lost connection it
      gets from another node, the request to disconnect. A registration
      can come between any two of them.
    * A node that is asked to disconnect closes the connection. What its
      processes got and what was sent to it before the request is not
      lost.
    * Two nodes that are connected again when the reports of the cut are
      handled can each remove the other and ignore the other's request:
      the connection stays, no names are exchanged, `sync/0` waits.
    * What the model does not have stops the check.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, RealRuns, ThreeNodes, TwoNodes}

  @moduletag :tlc
  @moduletag timeout: 1_800_000
  @file_name "test/fixtures/global_races.ex"
  @mod Fix.GlobalRaces

  setup_all do
    dir = GlaPlus.Fuzz.Race.tmp_dir("gla_global_races")
    :ok = TwoNodes.compile(dir, [@file_name])
    :ok = ThreeNodes.compile(dir, [])
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  defp two(name, fa, fb, opts) do
    Check.run(
      Map.merge(
        %{
          name: "global_races_" <> name,
          files: [@file_name],
          nodes: [left: [:alice], right: [:bob]],
          clients: [alice: {@mod, fa, [{:pid, :bob}]}, bob: {@mod, fb, [{:pid, :alice}]}],
          keep_alive: [:alice, :bob],
          checks: [:one_outcome],
          bounds: %{max_spawns: 1}
        },
        Map.new(opts)
      ),
      one_outcome_trace: false
    )
  end

  defp three(name, [fa, fb, fc], opts \\ []) do
    Check.run(
      Map.merge(
        %{
          name: "global_races_" <> name,
          files: [@file_name],
          nodes: [a: [:alice], b: [:bob], c: [:carol]],
          clients: [
            alice: {@mod, fa, [{:pid, :bob}, {:pid, :carol}]},
            bob: {@mod, fb, [{:pid, :alice}, {:pid, :carol}]},
            carol: {@mod, fc, [{:pid, :alice}, {:pid, :bob}]}
          ],
          connect_all: true,
          keep_alive: [:alice, :bob, :carol],
          checks: [:one_outcome],
          bounds: %{max_spawns: 1}
        },
        Map.new(opts)
      ),
      one_outcome_trace: false
    )
  end

  # Each trial has its own nodes. Run them one after the other while
  # the model checks the same three functions.
  defp compare(dir, name, funs, opts, trials) do
    check = Task.async(fn -> three(name, funs, opts) end)
    seen = for _ <- 1..trials, do: RealRuns.three(dir, @mod, funs, connect_all: true)
    {Task.await(check, :infinity), seen}
  end

  # (nil: the ends are not known, `terminals_reason` says why)
  defp ends(r) do
    assert is_list(r.terminals), Check.format(r)
    r.terminals |> Enum.map(&TwoNodes.norm/1) |> Enum.uniq() |> Enum.sort()
  end

  # what two real nodes gave, as an end of the model
  defp pair(dir, mod \\ @mod, fa, fb) do
    case RealRuns.two(dir, mod, fa, fb, where: true) do
      {:not_finished, _, _} = run -> run
      {a, b} -> %{alice: a, bob: b}
    end
  end

  # Does the model have the end with these results? (For programs with too
  # many states for all their ends: a random search for this one. Each
  # stops at the first run that has it, or that waits for ever.)
  defp has_end?(name, funs, results) do
    Enum.any?(1..10, fn seed ->
      r =
        three(name, funs,
          checks: [],
          expect_exit: [spawned1: :killed],
          finally: [{@mod, :not_end, results}],
          search: {:random, runs: 20_000, depth: 250, seed: seed}
        )

      assert r.kind in [:counterexample, :no_violation_found], Check.format(r)
      r.kind == :counterexample and r.property =~ "not_end"
    end)
  end

  describe "a registration and the exchange of names over a new connection" do
    # The exchange was done before any registration: `{:yes, :no}` only.
    @tag :full
    test "both sides of a cut can have the name", %{dir: dir} do
      r = two("both", :first2, :second2, expect_exit: [spawned1: :killed])

      assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)

      assert ends(r) == [
               %{alice: {:ok, :yes}, bob: {:ok, :no}},
               %{alice: {:ok, :yes}, bob: {:ok, :yes}}
             ]

      together =
        two("both_together", :first2, :second2,
          expect_exit: [spawned1: :killed],
          node_steps: :together
        )

      assert together.stats.node_steps_first.why == "GlaNodeStepsOk", Check.format(together)
      assert together.property == r.property
      assert ends(together) == ends(r)

      # (mostly both; under load real nodes showed `{:yes, :no}` as well)
      RealRuns.among(for(_ <- 1..5, do: pair(dir, :first2, :second2)), ends(r))

      # (and here the exchange comes after both)
      held = fn -> pair(dir, Fix.GlobalRaces.Held, :first2_held, :second2_held) end
      RealRuns.shows(held, %{alice: {:ok, :yes}, bob: {:ok, :yes}}, ends(r))
    end

    # The second node registers its own process. The resolver of the
    # name (`:global.random_exit_name/3`) kills the process of the larger
    # node, here the second, which is in `sync/0`: the first node hears
    # of it from a process that watches. The model had two ends, both
    # with `:done`.
    @tag :full
    test "the exchange then ends the process of the larger node", %{dir: dir} do
      r = two("killed", :waits2, :answers2, expect_exit: [bob: :killed])

      assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)

      assert ends(r) == [
               %{alice: {:ok, {:yes, :done}}, bob: {:ok, :no}},
               %{alice: {:ok, {:yes, :killed}}, bob: {:exit, :killed}},
               %{alice: {:ok, {:yes, :noproc}}, bob: {:exit, :killed}}
             ]

      # The watcher must have reported the death and the runner must be
      # gone. A process that still waits fails the test.
      trial = fn _ -> exchanged(dir) end

      runs = fn n ->
        trials = Task.async_stream(1..n, trial, max_concurrency: 3, timeout: :infinity)
        for {:ok, run} <- trials, do: run
      end

      # (the other end of the model: the second node had the name in time)
      seen = runs.(3)
      killed? = &match?(%{bob: {:exit, :killed}}, &1)
      seen = if Enum.any?(seen, killed?), do: seen, else: seen ++ runs.(6)
      RealRuns.among(seen, ends(r))
      assert Enum.any?(seen, killed?), "no run ends the second process: #{inspect(seen)}"
    end

    # A run in which the second process is killed never has its result: the
    # harness waits until its limit, and says that the process is gone. Any
    # other run that does not finish is a result, with the places where the
    # processes wait: the model has none, and the test fails.
    defp exchanged(dir) do
      case RealRuns.two(dir, @mod, :waits2, :answers2, where: true, limit_ms: 60_000) do
        {:not_finished, {{:ok, _} = first, :none}, %{right: []}} ->
          %{alice: first, bob: {:exit, :killed}}

        {:not_finished, _, _} = run ->
          run

        {a, b} ->
          %{alice: a, bob: b}
      end
    end

    # On three nodes that share their names the reports of the cut end
    # the other connections too, at any moment of the registrations. The
    # exhaustive check of this did not end in 25 minutes (one run does
    # not finish: the second node disconnects for a request that was
    # sent before the message to it). A random search finds the run in
    # which both have the name, which is what three nodes show.
    test "the same on three nodes with a shared mesh", %{dir: dir} do
      funs = [:first, :second, :idle]

      r =
        three("both3", funs,
          checks: [],
          expect_exit: [spawned1: :killed],
          finally: [{@mod, :not_both}],
          search: {:random, runs: 20_000, depth: 200, seed: 7}
        )

      assert r.kind == :counterexample, Check.format(r)
      assert r.property == "Fix.GlobalRaces.not_both/1"

      # (most runs; in one where the first name is known to the second
      # node in time, the second registration is refused)
      both = {{:ok, :yes}, {:ok, :yes}, {:ok, :ok}}
      run = fn -> RealRuns.three(dir, @mod, funs, connect_all: true, where: true) end
      seen = for(_ <- 1..2, do: run.()) ++ RealRuns.shows(run, both, fn _ -> true end)

      for other <- Enum.uniq(seen), other != both do
        case other do
          {{:ok, a}, {:ok, b}, {:ok, c}} ->
            assert has_end?("both3_other", funs, [a, b, c]), "not in the model: #{inspect(other)}"

          # (the message to the second node was lost with the connection,
          # the run of the model that does not finish)
          {:not_finished, {{:ok, :yes}, :none, {:ok, :ok}}, %{b: [{@mod, :second2, 1, _} | _]}} ->
            assert_waits_for_message(funs)
        end
      end
    end

    defp assert_waits_for_message(funs) do
      r =
        three("both3_waits", funs,
          checks: [],
          expect_exit: [spawned1: :killed],
          finally: [{@mod, :not_end, [:no_such_end, :ok, :ok]}],
          search: {:random, runs: 20_000, depth: 250, seed: 1}
        )

      assert r.kind == :counterexample and r.property == "Deadlock", Check.format(r)
      assert List.last(for %{proc: "bob"} = step <- r.trace, do: step.text) == "waits in receive"
    end
  end

  describe "a disconnect that a name server asks for" do
    # a - b is cut, and the reports make a disconnect from c. What a sent
    # to c before is in the connection ahead of all that. The cut of the
    # model dropped it: a deadlock that no node shows.
    # (49,768 states; the exit signal below is the untagged one)
    @tag :full
    test "does not lose what the node that disconnects had sent", %{dir: dir} do
      funs = [:tells_third, :idle, :told]
      {r, seen} = compare(dir, "told", funs, [], 5)

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert ends(r) == [%{alice: {:ok, :sent}, bob: {:ok, :ok}, carol: {:ok, :got}}]

      for result <- seen, do: assert(result == {{:ok, :sent}, {:ok, :ok}, {:ok, :got}})
    end
  end

  describe "other signals before a disconnect that a name server asks for" do
    # The model kept the messages and dropped the rest. (Two ends where
    # the end of the connection can come before the exit or the DOWN: the
    # process that ends has not ended yet. A link or a monitor that comes
    # after the end connects the nodes again: 150,180 and 237,330 states.)
    for {name, funs, opts, expected} <- [
          {"an exit signal", [:exits_third, :idle, :traps], [], [{{:ok, :sent}, {:ok, :bye}}]},
          {"a link and its exit signal", [:links_third, :idle, :traps],
           [bounds: %{max_spawns: 1}, expect_exit: [spawned1: :bye, spawned1: :noconnection]],
           [{{:ok, :sent}, {:ok, :bye}}, {{:ok, :sent}, {:ok, :noconnection}}]},
          {"a DOWN", [:ends_watched, :idle, :hears_end],
           [bounds: %{max_spawns: 1}, expect_exit: [spawned1: :bye]],
           [{{:ok, :sent}, {:ok, :bye}}, {{:ok, :sent}, {:ok, :noconnection}}]},
          {"a monitor and a message", [:watches_third, :idle, :watched],
           [expect_exit: [carol: :bye]],
           [{{:ok, :bye}, {:exit, :bye}}, {{:ok, :noconnection}, {:exit, :bye}}]}
        ] do
      @tag :full
      test "#{name} arrives", %{dir: dir} do
        funs = unquote(funs)
        expected = unquote(Macro.escape(expected))
        {r, seen} = compare(dir, "before_#{hd(funs)}", funs, unquote(Macro.escape(opts)), 3)

        verdict =
          if length(expected) == 1, do: {:pass, nil}, else: {:counterexample, "one_outcome"}

        assert {r.kind, r.property} == verdict, Check.format(r)
        assert ends(r) == for({a, c} <- expected, do: %{alice: a, bob: {:ok, :ok}, carol: c})

        for result <- seen do
          assert {a, {:ok, :ok}, c} = result
          assert {a, c} in expected
        end
      end
    end
  end

  describe "a server that is started under a global name" do
    # It registered on all nodes in one step: `true` only, a pass. The
    # new process registers itself, on one node after the other.
    for how <- [:starts_server, :starts_statem, :starts_supervisor] do
      if how != :starts_statem, do: @tag(:full)

      test "#{how}: is on one node before the other", %{dir: dir} do
        how = unquote(how)
        r = two("#{how}", :asked, how, bounds: %{max_spawns: 2})
        assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)

        assert ends(r) == [
                 %{alice: {:ok, false}, bob: {:ok, :ok}},
                 %{alice: {:ok, true}, bob: {:ok, :ok}}
               ]

        # (on a loaded machine the write can be there before the name
        # server is stopped: the other of the two ends)
        run = fn ->
          held = fn -> RealRuns.two(dir, @mod, :asked_held, :"#{how}_held", where: true) end

          case RealRuns.counted(held, "the lock of the first node", 5) do
            {:not_finished, _, _} = run -> run
            {a, b} -> %{alice: a, bob: b}
          end
        end

        # (5 times 5 runs at most)
        RealRuns.shows(run, %{alice: {:ok, false}, bob: {:ok, :ok}}, ends(r), 5)
      end
    end

    @tag :full
    test "one of two starts finds the name taken", %{dir: dir} do
      r = two("start_race", :races, :races, bounds: %{max_spawns: 2})
      assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)

      assert ends(r) == [
               %{alice: {:ok, {:mine, true}}, bob: {:ok, {:theirs, true}}},
               %{alice: {:ok, {:theirs, true}}, bob: {:ok, {:mine, true}}}
             ]

      RealRuns.among(for(_ <- 1..5, do: pair(dir, :races, :races)), ends(r))
    end

    @tag :full
    test "init/1 that gives no server removes the name before the starter is told", %{dir: dir} do
      r = two("start_refused", :looks, :refuses, expect_exit: [spawned1: :no])
      assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)
      refused = {:ok, {{:error, :no}, :undefined}}

      assert ends(r) == [
               %{alice: {:ok, {false, false}}, bob: refused},
               %{alice: {:ok, {true, false}}, bob: refused}
             ]

      RealRuns.among(for(_ <- 1..3, do: pair(dir, :looks, :refuses)), ends(r))
    end

    # as "both sides of a cut can have the name", with starts
    @tag :full
    test "a start on each side of a cut", %{dir: dir} do
      r =
        two("start_apart", :starts_apart, :starts_too,
          bounds: %{max_spawns: 2},
          expect_exit: [spawned1: :killed, spawned2: :killed]
        )

      assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)

      # (`:killed`: the exchange was before the new server's init/1)
      assert ends(r) == [
               %{alice: {:ok, :ok}, bob: {:ok, :killed}},
               %{alice: {:ok, :ok}, bob: {:ok, :ok}},
               %{alice: {:ok, :ok}, bob: {:ok, :taken}}
             ]

      # (mostly both; real nodes showed `:killed` as well)
      RealRuns.among(for(_ <- 1..3, do: pair(dir, :starts_apart, :starts_too)), ends(r))
    end
  end

  describe "a cut while a node has global's lock" do
    # The lockers of an exchange (and a registrar) delete their lock on
    # every node they had asked, with a request that connects again. The
    # model had two nodes without a link as the only end.
    @tag :full
    test "a cut during the exchange of names is mended", %{dir: dir} do
      r = two("mended", :cuts_twice, :nothing, observe: {@mod, :links})
      assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)
      assert Enum.sort(r.terminals) == [[], [{:left, :right}]]

      run = fn ->
        cut = fn -> RealRuns.two(dir, @mod, :cuts_when_locked, :holds_lock, where: true) end

        case RealRuns.counted(cut, "the lock of the exchange", 5) do
          {{:ok, linked}, {:ok, :ok}} -> for n <- linked, do: {:left, n}
          other -> other
        end
      end

      seen = for _ <- 1..2, do: run.()
      RealRuns.among(seen, r.terminals)
      RealRuns.shows(run, [{:left, :right}], r.terminals, 5)
    end

    # The node drops a name it is given without the lock, and what it
    # had under the name before (global.erl, insert_global_name). The
    # model kept the old owner: connected again and no name was no end.
    @tag :full
    test "a replacement that comes too late takes the old name away", %{dir: dir} do
      r = two("replaced", :replaces, :replaced, expect_exit: [bob: :killed])
      assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)

      # The model's second node looks once: nobody has the name and the nodes
      # are connected, or the first node has it. A real one (replaced_held/1)
      # looks again and again from the nodeup on, until it sees the first
      # node, and says what it saw. So `[:none, :left]` is a run in which the
      # first look can have the one end of the model, and `[:left]` (a slow
      # node that looks only when the names are exchanged) one in which it
      # has the other.
      has_look? = fn owner -> %{alice: {:ok, true}, bob: {:ok, {owner, [:left]}}} in ends(r) end
      assert has_look?.(:none)

      run = fn ->
        held = fn -> RealRuns.two(dir, @mod, :replaces_held, :replaced_held, where: true) end
        RealRuns.counted(held, "a replacement that comes after the cut", 5)
      end

      allowed? = fn
        {{:ok, :ok}, {:ok, [first | rest]}} -> rest in [[], [:left]] and has_look?.(first)
        _ -> false
      end

      RealRuns.shows(run, {{:ok, :ok}, {:ok, [:none, :left]}}, allowed?, 5)
    end
  end

  describe "slow name servers on real nodes" do
    # (The name servers are suspended for some hundred milliseconds. A
    # run in which that was not the wrong moment ends like one of the same
    # program without it.)
    #
    # Each of the two removes the other and ignores the other's request
    # to disconnect: they stay connected, and sync/0 does not return.
    # The model has this as a process that waits in sync/0 for ever
    # (test/step96_three_nodes_test.exs, "the rejoining node can
    # wait in sync forever").
    @tag :full
    test "two nodes can stay connected without exchanging names", %{dir: dir} do
      funs = [:held_rejoin, :holds_later, :holds_reports]
      run = fn -> RealRuns.three(dir, @mod, funs, connect_all: true, where: true) end
      waits = {{:ok, {:sync_waits, [:b]}}, {:ok, :ok}, {:ok, :ok}}

      # (a run that does not finish fails, with the places where it waits)
      finished? = &match?({{:ok, _}, {:ok, :ok}, {:ok, :ok}}, &1)
      seen = for(_ <- 1..2, do: run.()) ++ RealRuns.shows(run, waits, finished?)

      # What is looked for in the model is an end of another program: rejoins/2
      # beside two idle processes, which is held_rejoin/2 without the slow name
      # servers (the model's cannot be suspended) and without its pauses.
      for other <- Enum.uniq(seen), other != waits do
        assert {{:ok, {:ok, _} = ended}, {:ok, :ok}, {:ok, :ok}} = other

        assert has_end?("rejoins", [:rejoins, :idle, :idle], [ended, :ok, :ok]),
               "real nodes ran held_rejoin/2 and ended with #{inspect(ended)}, which " <>
                 "rejoins/2, the same without slow name servers, was not found to have in the model"
      end
    end
  end

  # A server's nodedown comes from its own node, the report of the same
  # cut from another one: no order between them, and the kernel (GnLost)
  # has both.
  @tag :full
  test "a report can come before the server's own nodedown", %{dir: dir} do
    # (this shows an order that real nodes give by themselves, so nothing is
    # held: on a machine that is too fast for few monitors there are more)
    run = fn n ->
      third =
        cond do
          n <= 4 -> :report_first
          n <= 10 -> :report_first_1m
          true -> :report_first_3m
        end

      funs = [:report_cuts, :report_passes, third]
      elem(RealRuns.three(dir, @mod, funs, connect_all: true, await: [:c]), 2)
    end

    RealRuns.shows(run, {:ok, :report}, [{:ok, :nodedown}], 20)
  end

  describe "what is not modelled stops the check" do
    test "a node stop with shared names" do
      r = three("stop", [:stopper, :idle, :idle])
      assert r.kind == :unsupported, Check.format(r)
      assert r.reason =~ "a node stop with connect_all: true is not modelled"
    end

    test "Node.list(:known)" do
      r = three("known", [:known, :idle, :idle])
      assert r.kind == :unsupported, Check.format(r)
      assert r.reason =~ "nodes(:known) includes remembered nodes"
    end

    # `node_type:` is the one option of monitor_nodes/2 the model has
    test "an option of monitor_nodes/2 other than node_type" do
      r = three("reasons", [:reasons, :idle, :idle])
      assert r.kind == :unsupported, Check.format(r)
      assert r.reason =~ "options other than node_type"

      r = three("hidden", [:hidden, :idle, :idle])
      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end
  end

  @tag :full
  test "a repeated cut can also race the first registration" do
    r = two("resolver", :left, :right, bounds: %{max_spawns: 2})
    assert r.kind == :counterexample and r.property == "NoCrash", Check.format(r)
    assert List.last(r.trace).text =~ "badmatch"
  end

  @tag :full
  test "a cut kills the waiting local resolver and the next exchange can complete", %{dir: dir} do
    r = two("cut_resolver", :cut_resolver, :take_name, bounds: %{max_spawns: 2})
    assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)

    assert Enum.any?(r.assumptions, fn text ->
             text =~ "custom :global resolvers" and text =~ "separate RPC request" and
               text =~ "discards the answer"
           end)

    killed = %{alice: {:ok, :killed}, bob: {:ok, :yes}}
    taken = %{alice: {:ok, :no_conflict}, bob: {:ok, :taken}}
    assert ends(r) == Enum.sort([killed, taken])
    RealRuns.shows(fn -> pair(dir, :cut_resolver, :take_name) end, killed, [taken], 5)
  end
end
