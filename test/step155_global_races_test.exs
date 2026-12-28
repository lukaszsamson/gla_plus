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
  alias GlaPlus.{Check, ThreeNodes, TwoNodes}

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
    seen = for _ <- 1..trials, do: ThreeNodes.run(dir, @mod, funs, connect_all: true)
    {Task.await(check, :infinity), seen}
  end

  # (nil: the ends are not known, `terminals_reason` says why)
  defp ends(r) do
    assert is_list(r.terminals), Check.format(r)
    r.terminals |> Enum.map(&TwoNodes.norm/1) |> Enum.uniq() |> Enum.sort()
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
      for _ <- 1..5 do
        {a, b} = TwoNodes.run(dir, @mod, :first2, :second2)
        assert %{alice: a, bob: b} in ends(r)
      end

      # (and for certain when the exchange comes after both)
      for _ <- 1..3 do
        assert TwoNodes.run(dir, Fix.GlobalRaces.Held, :first2_held, :second2_held) ==
                 {{:ok, :yes}, {:ok, :yes}}
      end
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
      # gone. A live process still waiting at the deadline fails the test.
      trial = fn _ ->
        TwoNodes.run(dir, @mod, :waits2, :answers2, where: true, limit_ms: 5_000)
      end

      trials = Task.async_stream(1..3, trial, max_concurrency: 3, timeout: :infinity)

      for result <- Enum.to_list(trials) do
        assert {:ok, {:not_finished, {{:ok, first}, :none}, %{right: []}}} = result
        assert first in for(e <- ends(r), e.bob == {:exit, :killed}, do: elem(e.alice, 1))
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
      seen = for _ <- 1..3, do: ThreeNodes.run(dir, @mod, funs, connect_all: true)

      for run <- seen do
        assert run in [
                 {{:ok, :yes}, {:ok, :yes}, {:ok, :ok}},
                 {{:ok, :yes}, {:ok, :no}, {:ok, :ok}},
                 {{:ok, :no}, {:ok, :yes}, {:ok, :ok}}
               ]
      end

      assert {{:ok, :yes}, {:ok, :yes}, {:ok, :ok}} in seen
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
        run = fn -> TwoNodes.run(dir, @mod, :asked_held, :"#{how}_held") end
        both = {{:ok, true}, {:ok, :ok}}
        seen = Stream.repeatedly(run) |> Stream.take(10) |> Enum.find(&(&1 != both))
        assert seen == {{:ok, false}, {:ok, :ok}}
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

      for _ <- 1..5 do
        {a, b} = TwoNodes.run(dir, @mod, :races, :races)
        assert %{alice: a, bob: b} in ends(r)
      end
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

      for _ <- 1..3 do
        {a, b} = TwoNodes.run(dir, @mod, :looks, :refuses)
        assert %{alice: a, bob: b} in ends(r)
      end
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
      for _ <- 1..3 do
        {a, b} = TwoNodes.run(dir, @mod, :starts_apart, :starts_too)
        assert %{alice: a, bob: b} in ends(r)
      end
    end
  end

  # The helper of the second node looks for global's lock until it sees it.
  # Under load the lock can come and go unseen (once in the matrix, on OTP
  # 27): both processes then wait for the helper's message, each in its own
  # receive and not in a call of :global. Such a run did not get to the cut
  # that the test is about and is made again; any other end is returned.
  defp locked_cut(dir, tries) do
    case TwoNodes.run(dir, @mod, :cuts_when_locked, :holds_lock, where: true) do
      {:not_finished, {:none, :none},
       %{left: [{@mod, :cuts_when_locked, 1, _} | _], right: [{@mod, :holds_lock, 1, _} | _]}}
      when tries > 0 ->
        locked_cut(dir, tries - 1)

      other ->
        other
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

      for _ <- 1..3 do
        assert locked_cut(dir, 5) == {{:ok, {[], [:right]}}, {:ok, :ok}}
      end
    end

    # The node drops a name it is given without the lock, and what it
    # had under the name before (global.erl, insert_global_name). The
    # model kept the old owner: connected again and no name was no end.
    @tag :full
    test "a replacement that comes too late takes the old name away", %{dir: dir} do
      r = two("replaced", :replaces, :replaced, expect_exit: [bob: :killed])
      assert r.kind == :counterexample and r.property == "one_outcome", Check.format(r)
      assert %{alice: {:ok, true}, bob: {:ok, {:none, [:left]}}} in ends(r)

      # (a slow second node looks only when the exchange of names is done)
      late = {{:ok, :ok}, {:ok, {true, [:left]}}}
      run = fn -> TwoNodes.run(dir, @mod, :replaces_held, :replaced_held) end

      # (a run in which the registrar was not stopped in time has the new
      # owner before the cut, and is not the case of this test)
      missed? = &match?({{:ok, :ok}, {:ok, {false, _}}}, &1)

      seen =
        Stream.repeatedly(run) |> Stream.take(10) |> Enum.find(&(&1 != late and not missed?.(&1)))

      assert seen == {{:ok, :ok}, {:ok, {true, [:none, :left]}}}
    end
  end

  describe "slow name servers on real nodes" do
    # (The name servers are suspended for some hundred milliseconds. A
    # run in which the nodes get too little time does not finish and is
    # not counted.)
    defp held(dir, funs) do
      for _ <- 1..5,
          {{:ok, first}, {:ok, :ok}, {:ok, :ok}} <-
            [ThreeNodes.run(dir, @mod, funs, connect_all: true)],
          do: first
    end

    # Each of the two removes the other and ignores the other's request
    # to disconnect: they stay connected, and sync/0 does not return.
    # The model has this as a process that waits in sync/0 for ever
    # (test/step96_three_nodes_test.exs, "the rejoining node can
    # wait in sync forever").
    @tag :full
    test "two nodes can stay connected without exchanging names", %{dir: dir} do
      seen = held(dir, [:held_rejoin, :holds_later, :holds_reports])
      assert {:sync_waits, [:b]} in seen
      assert Enum.uniq(seen) -- [{:ok, []}, {:sync_waits, [:b]}] == []
    end
  end

  # A server's nodedown comes from its own node, the report of the same
  # cut from another one: no order between them, and the kernel (GnLost)
  # has both.
  @tag :full
  test "a report can come before the server's own nodedown", %{dir: dir} do
    run = fn ->
      ThreeNodes.run(dir, @mod, [:report_cuts, :report_passes, :report_first],
        connect_all: true,
        await: [:c]
      )
    end

    seen = Stream.repeatedly(run) |> Stream.take(30) |> Stream.map(&elem(&1, 2))
    first = Enum.find(seen, &(&1 != {:ok, :nodedown}))
    assert first == {:ok, :report}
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

    @tag :full
    test "a disconnect while a resolver of the program runs" do
      r = two("resolver", :left, :right, bounds: %{max_spawns: 2})
      assert r.kind == :unsupported, Check.format(r)
      assert r.reason =~ "a disconnect while a resolver of a global name conflict runs"
    end
  end
end
