defmodule GlaPlus.Step192EventuallyTest do
  @moduledoc """
  `eventually:` (step 192): a predicate of the view that has to be true at
  some state of every fair run, also of a run that never ends. What a fair
  run is, is `GlaFair` in GlaKernel.tla; docs/design/FAIRNESS.md has the
  reasons.

    * programs with a known answer: the predicate holds; it does not in a
      run that has ended, that goes round for ever, that stays in one
      state, that is stuck;
    * controls: the same check with the fairness of one process, or of one
      pair of sender and receiver, taken out of a copy of the kernel fails
      by a cycle;
    * a run that a bound cuts off is no counterexample, and no pass;
    * `GlaFairRun` has the steps of the kernel's own list, and `GlaCanRun`
      is `ENABLED` of it, in every state of some programs.
  """
  use ExUnit.Case, async: false
  import ExUnit.CaptureIO
  alias GlaPlus.{Check, Diagnosis, Replay, RunDir, Scenario, TLC}
  alias GlaPlus.TLC.Output

  @moduletag :tlc
  @moduletag timeout: 600_000
  @fix Fix.Eventually

  defp scenario(name, opts) do
    Map.merge(
      %{name: "eventually_" <> name, files: ["test/fixtures/eventually.ex"], timeout: 200},
      Map.new(opts)
    )
  end

  defp server(mode), do: [server: {Fix.Eventually.Server, mode}]
  defp ask, do: {@fix, :ask, [{:pid, :server}]}
  defp answered(names \\ [:alice]), do: {@fix, :answered, [names]}
  defp done(names \\ [:alice]), do: {@fix, :done, [names]}

  defp beside_ticker do
    scenario("ticker",
      servers: server(:answers),
      clients: [alice: ask(), ticker: {@fix, :ticker, []}],
      eventually: [answered()]
    )
  end

  # The check of `dir` once more with another kernel (and definitions of
  # MC, and invariants)
  defp again(dir, changes, defs \\ "", invariants \\ nil) do
    to = dir <> "_again"
    File.rm_rf!(to)
    File.cp_r!(dir, to)
    on_exit(fn -> File.rm_rf!(to) end)
    change(to, "GlaKernel.tla", changes)

    if invariants do
      change(to, "MC.tla", [{"\nGlaMinInt == ", "\n" <> defs <> "GlaMinInt == "}])
      [head, _] = to |> Path.join("MC.cfg") |> File.read!() |> String.split("INVARIANTS\n")
      File.write!(Path.join(to, "MC.cfg"), head <> "INVARIANTS\n  #{invariants}\n")
    end

    {:finished, out} = TLC.run(to, timeout: 200)
    Output.parse(out)
  end

  defp change(dir, file, changes) do
    path = Path.join(dir, file)

    text =
      Enum.reduce(changes, File.read!(path), fn {from, to}, text ->
        assert [_, _] = String.split(text, from), "#{inspect(from)} is not there once in #{file}"
        String.replace(text, from, to)
      end)

    File.write!(path, text)
  end

  describe "the answer" do
    test "a server that answers each call" do
      r =
        Check.run(
          scenario("answers",
            servers: server(:answers),
            clients: [alice: ask(), bob: ask()],
            eventually: [answered([:alice, :bob])]
          )
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
      assert r.loop == nil
    end

    test "a server that stops without answering: the run has ended" do
      scenario =
        scenario("stops",
          servers: server(:stops),
          clients: [alice: ask()],
          eventually: [{@fix, :always}, answered()]
        )

      r = Check.run(scenario)
      assert r.kind == :counterexample, Check.format(r)

      # (TLC does not say which of the two it is: each was asked by itself)
      assert r.property == "Fix.Eventually.answered/2"

      assert %{kind: :eventually, index: 2, function: :answered, args: [[:alice]]} = r.violated
      assert r.loop == nil
      assert r.reason =~ "true in no state of a run that has ended"
      assert List.last(r.trace).text =~ "returns :no_answer"
      refute Check.format(r) =~ "for ever"

      # neither a script nor a diagnosis
      assert_raise ArgumentError, ~r/something never happens/, fn ->
        Replay.script(r, scenario)
      end

      assert {:error, text} = Diagnosis.run(r, scenario)
      assert text =~ "something never happens"
    end

    test "a request put back in the queue for ever: a cycle" do
      r =
        Check.run(
          scenario("puts_back",
            servers: server(:puts_back),
            clients: [alice: {@fix, :job, [{:pid, :server}]}],
            eventually: [done()]
          )
        )

      assert r.kind == :counterexample, Check.format(r)
      assert r.reason =~ "a run that never ends"

      # the steps from `loop` on are the cycle: the job is taken and put back
      cycle = Enum.filter(r.trace, &(&1.n >= r.loop))
      assert length(cycle) == 2
      assert Enum.all?(cycle, &(&1.proc == "server"))
      assert Enum.any?(cycle, &(&1.text =~ "casts {:job"))
      last = List.last(r.trace).n - 1

      assert Check.format(r) =~
               "from here the run goes back to step #{r.loop - 1}: it repeats the steps #{r.loop - 1} to #{last} for ever"
    end

    test "a process that goes round in one state is no run that has ended" do
      for {name, opts} <- [
            {"spinner", clients: [alice: {@fix, :spinner, []}]},
            {"continues", servers: server(:continues), clients: [alice: {@fix, :idle, []}]},
            {"machine",
             statems: [machine: {Fix.Eventually.Machine, nil}],
             clients: [alice: {@fix, :idle, []}]}
          ] do
        r = Check.run(scenario(name, [eventually: [{@fix, :never}]] ++ opts))
        assert r.kind == :counterexample, Check.format(r)
        assert r.loop != nil or r.reason =~ "repeats a step for ever", Check.format(r)
      end
    end

    # With the VIEW of the other checks TLC had the turn of one process
    # only from each state, no run was fair, and this passed.
    test "two processes whose steps lead to the same state" do
      r =
        Check.run(
          scenario("turners",
            clients: [alice: {@fix, :two_turners, []}],
            keep_alive: [:alice],
            shared_ets: true,
            bounds: %{max_spawns: 2},
            eventually: [{@fix, :never}]
          )
        )

      assert r.kind == :counterexample and r.loop != nil, Check.format(r)
      cycle = for s <- r.trace, s.n >= r.loop, do: s.proc
      assert Enum.sort(Enum.uniq(cycle)) == ["spawned1", "spawned2"]
      refute File.read!(Path.join(r.dir, "MC.cfg")) =~ "VIEW"
    end
  end

  describe "what is certain to happen" do
    test "the steps of a server beside a process that never ends" do
      r = Check.run(beside_ticker())
      # (no run ends, and that is no vacuous pass here)
      assert r.kind == :pass and r.exhaustive, Check.format(r)

      # without the server's: the ticker goes round, the call waits
      out =
        again(r.dir, [
          {"\\A p \\in Procs : ~GlaCanRun(p)", "\\A p \\in Procs \\ {server} : ~GlaCanRun(p)"},
          {"\\A p \\in Procs : []<><<GlaRanOrNot(p)>>_vars",
           "\\A p \\in Procs \\ {server} : []<><<GlaRanOrNot(p)>>_vars"}
        ])

      assert {:property, _} = out.outcome
      assert {:back, _} = out.loop
    end

    test "each message between two nodes, also beside two that talk for ever" do
      r =
        Check.run(
          scenario("nodes",
            nodes: [left: [:alice, :pinger], right: [:bob, :ponger]],
            clients: [
              alice: {@fix, :tell, [{:pid, :bob}]},
              pinger: {@fix, :ping, [{:pid, :ponger}]},
              bob: {@fix, :hear, []},
              ponger: {@fix, :pong, [{:pid, :pinger}]}
            ],
            eventually: [done([:alice, :bob])]
          )
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)

      out =
        again(r.dir, [
          {"\\A p, q \\in Procs : ~ENABLED",
           "\\A p \\in Procs \\ {alice}, q \\in Procs : ~ENABLED"},
          {"\\A p \\in Procs : \\A q \\in Procs : []<><<GlaGotOrNot",
           "\\A p \\in Procs \\ {alice} : \\A q \\in Procs : []<><<GlaGotOrNot"}
        ])

      assert {:property, _} = out.outcome
      assert {:back, _} = out.loop
    end

    test "a timer that is due" do
      r =
        Check.run(
          scenario("timer",
            servers: server(:waits),
            clients: [alice: {@fix, :idle, []}],
            clock: :quiet,
            eventually: [{@fix, :woken}]
          )
        )

      assert r.kind == :pass and r.exhaustive, Check.format(r)
    end
  end

  describe "what is not" do
    test "a cut" do
      nodes = [left: [:alice], right: [:bob]]

      for {name, alice, bob} <- [
            {"cut", {@fix, :cut, [{:pid, :bob}]}, {@fix, :idle, []}},
            {"cut_when_told", {@fix, :cut_when_told, [{:pid, :bob}]},
             {@fix, :tell, [{:pid, :alice}]}}
          ] do
        s =
          scenario(name,
            nodes: nodes,
            clients: [alice: alice, bob: bob],
            keep_alive: [:alice, :bob],
            eventually: [done([:alice])]
          )

        r = Check.run(s)
        assert r.kind == :counterexample and r.loop == nil, Check.format(r)
        assert r.reason =~ ~r/is stuck: .*cut.* can happen or not/

        # what does not wait for it holds
        r = Check.run(%{s | eventually: [done([:bob])]})
        assert r.kind == :pass and r.exhaustive, Check.format(r)
      end
    end

    test "the stop of a node, and the timeout of a call" do
      for {name, opts} <- [
            {"stop",
             nodes: [left: [:alice], right: [:bob]],
             clients: [alice: {@fix, :stop_node, [:right]}, bob: {@fix, :idle, []}]},
            {"timeout",
             servers: server(:forgets),
             clients: [alice: {@fix, :ask_in_time, [{:pid, :server}]}],
             bounds: %{max_call_timeouts: 1}}
          ] do
        r = Check.run(scenario(name, [eventually: [done()]] ++ opts))
        assert r.kind == :counterexample and r.loop == nil, Check.format(r)
        assert r.reason =~ "nothing more is certain to happen"
      end
    end
  end

  describe "bounds" do
    test "a full mailbox: inconclusive" do
      r =
        Check.run(
          scenario("mailbox",
            servers: server(:answers),
            clients: [alice: {@fix, :flood, [{:pid, :server}]}],
            eventually: [{@fix, :never}]
          )
        )

      assert r.kind == :inconclusive, Check.format(r)
      assert r.reason =~ "mailbox bound exceeded at server"
    end

    test "a budget of timers: no counterexample, and no pass where no run gets there" do
      scenario =
        scenario("budget",
          servers: server(:waits),
          clients: [alice: {@fix, :idle, []}],
          bounds: %{max_timer_fires: 0},
          eventually: [{@fix, :woken}]
        )

      r = Check.run(scenario)
      assert r.kind == :inconclusive, Check.format(r)
      assert r.reason =~ "no run makes Fix.Eventually.woken/1 true within the bounds"
      assert r.reason =~ "max_timer_fires: 0"

      # one that is true before the budget matters: a pass, as today one
      # that is not exhaustive
      r = Check.run(%{scenario | eventually: [done()]})
      assert r.kind == :pass and not r.exhaustive, Check.format(r)
      assert Check.format(r) =~ "not exhaustive"
    end
  end

  test "what is asked of the ends of runs still needs an end" do
    r = Check.run(Map.put(beside_ticker(), :finally, [{@fix, :always}]))
    assert r.kind == :inconclusive, Check.format(r)
    assert r.reason =~ "vacuous"
  end

  test "a predicate that is not true or false stops the check" do
    r =
      Check.run(
        scenario("no_boolean",
          clients: [alice: {@fix, :idle, []}],
          eventually: [{@fix, :no_boolean}]
        )
      )

    assert r.kind == :unsupported, Check.format(r)
    assert r.reason =~ "Fix.Eventually.no_boolean/1 returned :yes"
  end

  test "a random search, and an entry that is no function, are refused" do
    random = Map.put(beside_ticker(), :search, {:random, runs: 10})
    message = ~r/search: {:random, ...} cannot be used with eventually:/
    assert_raise ArgumentError, message, fn -> Scenario.new(random) end

    # (as mix gla.check --random sets it)
    s = %{Scenario.new(beside_ticker()) | search: {:random, runs: 10}}
    assert_raise ArgumentError, message, fn -> Check.run(s) end

    assert_raise ArgumentError, ~r/eventually: takes a list of Elixir functions/, fn ->
      Scenario.new(Map.put(beside_ticker(), :eventually, ["Answered"]))
    end
  end

  test "the steps of a node are taken apart" do
    s = %{
      name: "eventually_apart",
      clients: [alice: {@fix, :idle, []}, bob: {@fix, :idle, []}],
      nodes: [left: [:alice], right: [:bob]],
      node_steps: :together
    }

    without = System.get_env("GLA_NODE_STEPS") != "0"
    assert Scenario.node_steps?(Scenario.new(s)) == without
    refute Scenario.node_steps?(Scenario.new(Map.put(s, :eventually, [done()])))
  end

  test "mix gla.check says that there is no script and no diagnosis" do
    path =
      Path.join(System.tmp_dir!(), "gla_eventually_#{System.unique_integer([:positive])}.exs")

    on_exit(fn -> File.rm(path) end)

    s =
      scenario("task",
        servers: server(:stops),
        clients: [alice: ask()],
        eventually: [answered()]
      )

    File.write!(path, inspect(s, limit: :infinity))

    out =
      capture_io(fn ->
        assert catch_exit(Mix.Tasks.Gla.Check.run([path, "--replay", "--diagnose"])) ==
                 {:shutdown, 1}
      end)

    assert out =~ "COUNTEREXAMPLE  Fix.Eventually.answered/2"

    assert out =~
             "No order comparison (a counterexample of eventually: is a run in which something never happens"

    assert out =~ "replay: not written (a counterexample of eventually:"
  end

  describe "the kernel" do
    defp block(text, from, to) do
      [_, rest] = String.split(text, from, parts: 2)
      [body | _] = String.split(rest, to, parts: 2)
      body
    end

    defp names(text), do: Regex.scan(~r/\b[A-Z]\w+(?=\()/, text) |> List.flatten() |> Enum.uniq()

    test "GlaFair has the steps of GlaProcessStep and GlaAllSteps but for those that are not certain" do
      text = File.read!(Path.join(RunDir.priv(), "tla/GlaKernel.tla"))
      steps = names(block(text, "\nGlaProcessStep(p, gla_clear) ==", "\n(* The unused parameter"))
      run = names(block(text, "\nGlaFairRun(p) ==", "\nGlaUnsure(d) =="))

      assert Enum.sort(steps -- ["CalmWith"]) ==
               Enum.sort(run ++ ~w(Bury CallTimeout StartTimeout NodeDown NodeUp))

      all = block(text, "\nGlaAllSteps(gla_any) ==", "\nGlaOrdinaryAfter ==")

      all =
        names(all) ++
          (Regex.scan(~r/\b(?:ConnectPending|GnPartition|GnReach|GnResolved|Tick)\b/, all)
           |> List.flatten())

      fair = block(text, "\nGlaUnsure(d) ==", "\n\\* A step that can lead back")
      for name <- all -- ["GlaProcessStep"], do: assert(fair =~ ~r/\b#{name}\b/, name)
      assert fair =~ "PgDeliver(q)"

      # and each of them is in both halves of GlaFair
      rests = block(text, "\nGlaRests(gla_any) ==", "\nGlaFair(gla_any) ==")
      always = block(text, "\nGlaFair(gla_any) ==", "\n(* A run in which a timer")

      for [_, name] <- Regex.scan(~r/^(GlaFair\w+)\(\w+\) ==/m, fair),
          name not in ["GlaFairSignal", "GlaFairPg"] do
        assert rests =~ "GlaCanDo(#{name}, ", name
        assert always =~ "GlaTookOrNot(#{name}, ", name
      end
    end

    # (what TLC cannot work out for a process with much code: GlaKernel)
    @can """
    GlaRule == halt # <<>> \\/ \\A p \\in Procs : GlaCanRun(p) = ENABLED <<GlaFairRun(p)>>_GlaFairVars
    """

    @tag :full
    test "GlaCanRun is ENABLED of GlaFairRun" do
      for {name, opts} <- [
            {"ticker",
             servers: server(:answers), clients: [alice: ask(), tim: {@fix, :ticker, []}]},
            {"stops", servers: server(:stops), clients: [alice: ask(), bob: ask()]},
            {"back",
             servers: server(:puts_back), clients: [alice: {@fix, :job, [{:pid, :server}]}]},
            {"spinner", clients: [alice: {@fix, :spinner, []}]},
            {"continues", servers: server(:continues), clients: [alice: {@fix, :idle, []}]},
            {"machine",
             statems: [machine: {Fix.Eventually.Machine, nil}],
             clients: [alice: {@fix, :idle, []}]},
            {"turners",
             clients: [alice: {@fix, :two_turners, []}], keep_alive: [:alice], shared_ets: true}
          ] do
        r = Check.run(scenario("can_" <> name, [eventually: [{@fix, :always}]] ++ opts))
        assert r.kind == :pass, Check.format(r)
        assert again(r.dir, [], @can, "GlaRule").outcome == :no_error, name
      end
    end
  end
end
