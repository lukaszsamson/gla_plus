defmodule GlaPlus.Step201FewerStatesTest do
  @moduledoc """
  `eventually:` and `leads_to:` of programs with many states (step 201). A check
  that comes to more than some thousand states starts again without `last` in
  them (priv/tla/GlaLive.inc). Here it does so at the second state.

    * both checks give the same verdict, also where two processes lead from one
      state to the same one, where a process goes round in one state, and where
      a process has steps of two kinds;
    * controls: the VIEW without the note passes a wrong program, and a
      condition left out of the note's list makes a right one fail, by a cycle;
    * the note says of each step and each state what the kernel says;
    * a counterexample is a run of the model with every step in it.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.{Check, NotedSteps, TLC}
  alias GlaPlus.TLC.Output

  @moduletag :tlc
  @moduletag timeout: 600_000
  @fix Fix.FewerStates
  @ev Fix.Eventually

  setup do
    on_exit(fn -> Application.delete_env(:gla_plus, :liveness_states) end)
  end

  defp scenario(name, opts) do
    Map.merge(
      %{
        name: "fewer_" <> name,
        files: ["test/fixtures/fewer_states.ex", "test/fixtures/eventually.ex"],
        timeout: 200
      },
      Map.new(opts)
    )
  end

  defp done(names), do: [{@ev, :done, [names]}]

  defp small(scenario) do
    Application.put_env(:gla_plus, :liveness_states, 100_000)
    r = Check.run(scenario)
    assert [{"MC", _} | _] = r.stats.tlc_runs
    refute List.keymember?(r.stats.tlc_runs, "live", 0)
    r
  end

  defp by_views(scenario) do
    Application.put_env(:gla_plus, :liveness_states, 2)
    r = Check.run(scenario)
    assert [{"MC", _}, {"live", _} | _] = r.stats.tlc_runs
    r
  end

  # the verdict of both
  defp both(scenario) do
    a = small(scenario)
    b = by_views(scenario)
    assert {a.kind, a.property, a.exhaustive} == {b.kind, b.property, b.exhaustive}
    b
  end

  defp turners do
    scenario("turners",
      clients: [alice: {@ev, :two_turners, []}],
      keep_alive: [:alice],
      shared_ets: true,
      bounds: %{max_spawns: 2},
      eventually: [{@ev, :never}]
    )
  end

  # What each process does in a trace. (Which of the runs that break the
  # property TLC finds first, and so the order in which processes take turns,
  # differs between the two checks.)
  # (A timer's message arrives in a step of the clock that is shown under
  # the process: it has no order with what the process does before it
  # takes the message. Those steps are compared as a set, behind the rest.)
  defp by_process(r) do
    {arrivals, own} = Enum.split_with(r.trace, &String.starts_with?(&1.text, "timer:"))
    {Enum.group_by(own, & &1.proc, & &1.text), Enum.sort(Enum.map(arrivals, &{&1.proc, &1.text}))}
  end

  # The check by views once more with something changed: {file, from, to}
  defp again(dir, config, module, changes, fingerprint \\ 0) do
    to = dir <> "_again"
    File.rm_rf!(to)
    File.cp_r!(dir, to)
    on_exit(fn -> File.rm_rf!(to) end)

    for {file, from, new} <- changes do
      path = Path.join(to, file)
      text = File.read!(path)
      assert [_, _] = String.split(text, from), "#{inspect(from)} is not there once in #{file}"
      File.write!(path, String.replace(text, from, new))
    end

    {:finished, out} =
      TLC.run(to, config: config, module: module, timeout: 200, fingerprint: fingerprint)

    Output.parse(out)
  end

  # Which of two steps into one state is kept is up to the order in which
  # TLC takes the successors of a state, that of their fingerprints: any
  # change of the kernel's state is another draw. A wrong check passes with
  # one of these functions.
  defp passes?(dir, config, module, changes) do
    Enum.any?(0..7, &(again(dir, config, module, changes, &1).outcome == :no_error))
  end

  describe "steps that lead from one state to the same state" do
    test "of two processes: the VIEW alone passes, with the note it does not" do
      r = by_views(turners())
      assert r.kind == :counterexample and r.loop != nil, Check.format(r)

      # the trace has the steps of both
      cycle = for s <- r.trace, s.n >= r.loop, do: s.proc
      assert Enum.sort(Enum.uniq(cycle)) == ["spawned1", "spawned2"]

      # the false pass of step 192
      view = [{"eventually_1.cfg", "CHECK_DEADLOCK", "VIEW view\nCHECK_DEADLOCK"}]
      assert passes?(r.dir, "eventually_1.cfg", "MC.tla", view)

      # ... and of a note that is asked of the step that TLC kept alone
      one = [
        {"GlaLive.tla", "!.to = Append(@, <<gla_what, gla_to>>)",
         "!.to = IF \\E n \\in 1..Len(@) : @[n][2] = gla_to THEN @ ELSE Append(@, <<gla_what, gla_to>>)"}
      ]

      assert passes?(r.dir, "live.cfg", "GlaLive.tla", one)
    end

    test "of two that go on for ever beside one that has one thing to do" do
      s =
        scenario("rivals",
          clients: [alice: {@fix, :rivals, []}],
          shared_ets: true,
          keep_alive: [:alice],
          eventually: done([:alice])
        )

      r = by_views(s)
      assert r.kind == :pass and r.exhaustive, Check.format(r)

      # (it is spawned3 that would starve)
      out =
        again(r.dir, "live.cfg", "GlaLive.tla", [
          {"GlaLive.tla", "\\A i \\in GlaConditions :",
           "\\A i \\in GlaConditions \\ {<<\"run\", spawned3, NoProc>>} :"}
        ])

      assert {:property, _} = out.outcome
      assert {:back, _} = out.loop
    end
  end

  describe "a step that leads back to its own state" do
    @tag :full
    test "is a step of a process that goes on" do
      s = scenario("spinner", clients: [alice: {@ev, :spinner, []}], eventually: [{@ev, :never}])
      assert both(s).kind == :counterexample

      # it does not keep another from its step
      s =
        scenario("beside_spinner",
          clients: [alice: {@ev, :spinner, []}, bob: {@ev, :idle, []}],
          eventually: done([:bob])
        )

      assert both(s).kind == :pass
    end

    # Alone, the process that can leave does. (Which way a choice goes is not
    # said to be fair: beside another process that goes round it need not. The
    # two checks must agree on both.)
    @tag :full
    test "or leaves it" do
      chooser = {@fix, :chooser, []}
      s = scenario("chooser", clients: [alice: chooser], eventually: done([:alice]))
      assert both(s).kind == :pass

      for {name, other} <- [spinner: {@ev, :spinner, []}, chooser: chooser] do
        s =
          scenario("chooser_and_#{name}",
            clients: [alice: chooser, bob: other],
            eventually: done([:alice])
          )

        r = both(s)
        assert r.kind == :counterexample and r.loop != nil, Check.format(r)
        cycle = for s <- r.trace, s.n >= r.loop, do: s.proc
        assert Enum.sort(Enum.uniq(cycle)) == ["alice", "bob"]
      end
    end

    test "asks in vain until another has done its part" do
      s =
        scenario("poll",
          clients: [alice: {@fix, :owner, []}],
          shared_ets: true,
          eventually: done([:alice])
        )

      assert both(s).kind == :pass
    end
  end

  # alice always has a message of her own to take, and one on its way to her
  test "steps of two kinds, and only one of them is taken" do
    s =
      scenario("busy",
        nodes: [left: [:alice], right: [:bob]],
        clients: [alice: {@fix, :busy, []}, bob: {@ev, :tell, [{:pid, :alice}]}],
        eventually: done([:alice])
      )

    r = both(s)
    assert r.kind == :pass and r.exhaustive, Check.format(r)

    for left_out <- [
          "<<\"signal\", bob, alice>>",
          "<<\"run\", bob, NoProc>>"
        ] do
      out =
        again(r.dir, "live.cfg", "GlaLive.tla", [
          {"GlaLive.tla", "\\A i \\in GlaConditions :",
           "\\A i \\in GlaConditions \\ {#{left_out}} :"}
        ])

      assert {:property, _} = out.outcome, left_out
      assert {:back, _} = out.loop
    end
  end

  @tag :full
  test "leads_to: which entry it is, where it began, and a predicate that reads the last step" do
    s = %{
      name: "fewer_leads_to",
      files: ["test/fixtures/leads_to.ex"],
      timeout: 200,
      servers: [desk: {Fix.LeadsTo.Desk, :drops_second}],
      clients: [alice: {Fix.LeadsTo, :post, [{:pid, :desk}, [:a, :b]]}],
      leads_to: [
        {{Fix.LeadsTo, :always}, {Fix.LeadsTo, :always}},
        {{Fix.LeadsTo, :open}, {Fix.LeadsTo, :closed}}
      ]
    }

    a = small(s)
    b = by_views(s)
    assert b.kind == :counterexample, Check.format(b)
    assert Map.delete(b.violated, :step) == Map.delete(a.violated, :step)
    assert by_process(b) == by_process(a)

    # the step after which the question was open: the server took the second cast
    for r <- [a, b] do
      assert Enum.find(r.trace, &(&1.n == r.violated.step)).text =~ "handle_cast({:ask, :b})"
    end

    calls = fn mode, opts ->
      Map.merge(
        %{
          name: "fewer_answered_#{mode}",
          files: ["test/fixtures/leads_to.ex"],
          timeout: 200,
          servers: [server: {Fix.LeadsTo.Server, mode}],
          clients: [
            alice: {Fix.LeadsTo, :ask, [{:pid, :server}]},
            tim: {Fix.LeadsTo, :ticker, []}
          ],
          leads_to: GlaPlus.Laws.answered(server: [:alice])
        },
        Map.new(opts)
      )
    end

    assert both(calls.(:late, [])).kind == :pass
    assert both(calls.(:stops, keep_alive: [:alice])).kind == :counterexample
    assert both(calls.(:stops, [])).kind == :pass
  end

  @tag :full
  test "a trace has the steps that the small check shows" do
    server = fn mode, clients, opts ->
      scenario(
        "trace_#{mode}",
        [servers: [server: {Fix.Eventually.Server, mode}], clients: clients] ++ opts
      )
    end

    scenarios = [
      scenario("trace_one", clients: [alice: {@ev, :idle, []}], eventually: [{@ev, :never}]),
      scenario("trace_two",
        clients: [alice: {@ev, :hear, []}, bob: {@ev, :tell, [{:pid, :alice}]}],
        eventually: [{@ev, :never}]
      ),
      server.(:waits, [alice: {@ev, :idle, []}], eventually: [{@ev, :never}])
    ]

    for s <- scenarios do
      a = small(s)
      b = by_views(s)
      assert a.kind == :counterexample and b.kind == :counterexample
      assert by_process(a) == by_process(b), Check.format(a) <> Check.format(b)
      assert a.reason == b.reason
      # no field of the smaller check gets into the report
      refute Check.format(b) =~ "gla_open"
    end
  end

  @tag :full
  test "what is no counterexample of eventually: a deadlock, and a budget" do
    waits = [clients: [alice: {@ev, :hear, []}], eventually: done([:alice])]
    r = both(scenario("deadlock", waits))
    assert r.property == "Deadlock"

    s =
      scenario("budget",
        servers: [server: {Fix.Eventually.Server, :waits}],
        clients: [alice: {@ev, :idle, []}],
        bounds: %{max_timer_fires: 0},
        eventually: [{@ev, :woken}]
      )

    r = both(s)
    assert r.kind == :inconclusive and r.reason =~ "no run makes Fix.Eventually.woken/1 true"
  end

  # (TLC has to ask of a state right after it has worked out its steps)
  test "a note of another state stops the check" do
    r = by_views(turners())

    out =
      again(r.dir, "live.cfg", "GlaLive.tla", [
        {"GlaLive.tla", "[GlaNoSteps EXCEPT !.at = gla_at,",
         "[GlaNoSteps EXCEPT !.at = <<gla_at[1], gla_open, 0>>,"}
      ])

    assert {:error, text} = out.outcome
    assert text =~ "GLA_NOTE"
  end

  test "with more workers, and from the cache" do
    r = by_views(Map.put(turners(), :workers, 4))
    assert r.kind == :counterexample and r.loop != nil, Check.format(r)

    # (each check of this one is in a directory of its own, so the name decides)
    s =
      scenario("cached_#{System.pid()}",
        clients: [alice: {@fix, :rivals, []}],
        shared_ets: true,
        workers: 4,
        keep_alive: [:alice],
        eventually: done([:alice])
      )

    a = by_views(s)
    assert a.kind == :pass
    first = Check.run(s, cache: true)
    again = Check.run(s, cache: true)
    assert again.stats[:cache_hit] and first.stats[:cache_hit] == nil
    assert {again.kind, again.stats.distinct} == {:pass, a.stats.distinct}
  end

  test "what could read the last step is checked with it" do
    Application.put_env(:gla_plus, :liveness_states, 2)
    r = Check.run(Map.put(turners(), :checks, [:no_unexpected_messages]))
    assert r.kind == :counterexample
    assert [{"MC", _}] = r.stats.tlc_runs
  end

  describe "the note is what the kernel says" do
    defp same(scenarios) do
      Application.put_env(:gla_plus, :liveness_states, 100_000)

      for s <- scenarios do
        case NotedSteps.compare(s) do
          {:ok, states} -> assert states > 1, s.name
          {:differs, text} -> flunk("#{s.name} differs:\n" <> text)
          other -> flunk("#{s.name}: #{inspect(other)}")
        end
      end
    end

    defp of(name, file, opts) do
      Map.merge(
        %{
          name: "noted_" <> name,
          files: ["test/fixtures/#{file}.ex"],
          bounds: %{min_int: -100, max_int: 10_000, max_spawns: 5},
          allow_crash: true,
          timeout: 200
        },
        Map.new(opts)
      )
    end

    @tag :full
    test "steps, messages between nodes, loops" do
      same([
        scenario("noted_busy",
          nodes: [left: [:alice], right: [:bob]],
          clients: [alice: {@fix, :busy, []}, bob: {@ev, :tell, [{:pid, :alice}]}]
        ),
        scenario("noted_choosers",
          clients: [alice: {@fix, :chooser, []}, bob: {@fix, :chooser, []}]
        )
      ])
    end

    @tag :full
    test "exits, timers, a clock, :pg, a cut, :global" do
      pair = [nodes: [left: [:alice], right: [:bob]], keep_alive: [:alice, :bob]]

      two = fn mod, a, b ->
        pair ++ [clients: [alice: {mod, a, [{:pid, :bob}]}, bob: {mod, b, [{:pid, :alice}]}]]
      end

      one = fn mod, fun -> [clients: [c1: {mod, fun, []}], keep_alive: [:c1]] end

      same([
        of("monitors", "order_fixes", [async_signals: true] ++ one.(Fix.OrderFixes, :monitors)),
        of("timers", "clock", [clock: true] ++ one.(Fix.Clock, :two_timers)),
        of("registry", "models", one.(Fix.Mod, :registry_down)),
        of("restart", "sup", [clock: :quiet] ++ one.(Fix.Sup, :restart)),
        of("pg", "pg_monitor", two.(Fix.PgMonitor, :watch, :join)),
        of("cut", "late_lookup", two.(Fix.LateLookup, :watches_dead_cut, :sends_dead)),
        of("global", "global_races", two.(Fix.GlobalRaces, :asked, :starts_statem))
      ])
    end

    test "the comparison finds a difference" do
      s =
        scenario("noted_control",
          clients: [alice: {@ev, :hear, []}, bob: {@ev, :tell, [{:pid, :alice}]}]
        )

      Application.put_env(:gla_plus, :liveness_states, 100_000)

      for {from, to} <- [
            {"\"recv\", \"receive\", \"timeout\"", "\"recv\", \"timeout\""},
            {"!.away = @ \\cup gla_what,", "!.away = @,"}
          ] do
        change = fn text ->
          assert [_, _] = String.split(text, from)
          String.replace(text, from, to)
        end

        assert {:differs, _} = NotedSteps.compare(s, 60, change)
      end
    end
  end
end
