defmodule GlaPlus.Step204FairStepsTest do
  @moduledoc """
  What the kernel says can happen is what `Next` has a step for (step 204). In every
  state of the programs below each condition of `GlaFair` can be met, as the
  kernel's predicates say, exactly when a step from there meets it, and
  `GlaStepOf` (priv/tla/GlaLive.inc) says so of the same steps
  (test/support/fair_steps.ex).

  The programs are chosen so that each kind of condition, and nearly each kind of
  step, is in at least one. `scripts/fair_steps.sh` does the same for every
  scenario of whole test files.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.FairSteps

  @moduletag :tlc
  @moduletag :full
  @moduletag timeout: 600_000
  # seconds for one comparison
  @limit 120

  defp scenario(name, files, opts) do
    {bounds, opts} = Keyword.pop(opts, :bounds, [])

    Map.merge(
      %{
        name: "fair_steps_" <> name,
        files: for(file <- List.wrap(files), do: "test/fixtures/#{file}.ex"),
        bounds: Map.merge(%{max_spawns: 2}, Map.new(bounds))
      },
      Map.new(opts)
    )
  end

  defp one(name, files, mod, fun, opts \\ []) do
    scenario(name, files, [clients: [alice: {mod, fun, []}], keep_alive: [:alice]] ++ opts)
  end

  # a process on each of two nodes, each with the pid of the other
  defp two(name, file, mod, left, right, opts \\ []) do
    scenario(
      name,
      file,
      [
        nodes: [left: [:alice], right: [:bob]],
        clients: [alice: {mod, left, [{:pid, :bob}]}, bob: {mod, right, [{:pid, :alice}]}],
        keep_alive: [:alice, :bob]
      ] ++ opts
    )
  end

  defp three(name, file, mod, funs, opts) do
    names = [:alice, :bob, :carol]

    clients =
      for {who, fun} <- Enum.zip(names, funs),
          do: {who, {mod, fun, for(other <- names -- [who], do: {:pid, other})}}

    scenario(
      name,
      file,
      [nodes: [a: [:alice], b: [:bob], c: [:carol]], clients: clients, keep_alive: names] ++ opts
    )
  end

  # The kinds of condition that some step of the programs met, with the `act` of
  # the step.
  defp same(scenarios) do
    Enum.flat_map(scenarios, fn s ->
      case FairSteps.compare(s, limit: @limit) do
        {:ok, %{states: states, seen: seen}} ->
          assert states > 1, s.name
          for {kind, act, _} <- seen, do: {kind, act}

        {:differs, text} ->
          flunk("#{s.name} differs:\n" <> text)

        other ->
          flunk("#{s.name}: #{inspect(other)}")
      end
    end)
    |> Enum.uniq()
  end

  defp inside do
    [
      # a monitor of a process that is gone, exits
      scenario("life", "lifecycle",
        servers: [watcher: {Fix.Watcher, :monitor}, worker: {Fix.Worker, nil}],
        clients: [
          c1: {Fix.LifecycleClient, :crash_then_watch, [{:pid, :watcher}, {:pid, :worker}]}
        ]
      ),
      one("timers", "clock", Fix.Clock, :two_timers,
        clock: true,
        bounds: [max_timer_fires: 2, max_int: 10_000]
      ),
      # (more timers than the bound allows: the step that stops the check)
      one("budget", "clock", Fix.Clock, :two_timers, bounds: [max_timer_fires: 1]),
      one("registry", "models", Fix.Mod, :registry_down, bounds: [max_spawns: 3]),
      one("pg", "pg_monitor", Fix.PgMonitor, :member_dies),
      one("named", ["counter", "plan"], Fix.Plan, :named_server, bounds: [max_spawns: 1]),
      # a message behind an alias that has ended
      one("task", "task", Fix.Task, :async, async_signals: :all),
      scenario("door", "statem",
        statems: [fsm: {Fix.Door, 42}],
        clients: [
          c1: {Fix.StatemClient, :enter, [{:pid, :fsm}]},
          c2: {Fix.StatemClient, :unlock, [{:pid, :fsm}]}
        ],
        async_signals: :all
      ),
      # a timeout of a call, which is not certain, and gla_owed
      scenario("answered", "leads_to",
        servers: [server: {Fix.LeadsTo.Server, :late}],
        clients: [
          alice: {Fix.LeadsTo, :ask, [{:pid, :server}]},
          tim: {Fix.LeadsTo, :ticker, []}
        ],
        leads_to: GlaPlus.Laws.answered(server: [:alice])
      ),
      scenario("call_timeout", "gs_rest",
        servers: [s1: {Fix.Rest.Slow, 0}],
        clients: [c1: {Fix.Rest.Slow, :bump_with_timeout, [{:pid, :s1}]}],
        bounds: [max_call_timeouts: 1]
      )
    ]
  end

  defp between_nodes do
    [
      two("pg_nodes", "pg_monitor", Fix.PgMonitor, :watch, :join),
      two("cut_call", "remote_call", Fix.RemoteCall, :asks_again, :serves),
      two("far_timeout", "remote_call", Fix.RemoteCall, :asks_soon, :serves,
        bounds: [max_call_timeouts: 1]
      ),
      two("restart", "node_restart", Fix.NodeRestart, :watch, :named),
      two("lock", "plan", Fix.Plan, :lock_on_peer, :lock_after_disconnect),
      two("erpc", "erpc_abandon", Fix.ErpcAbandon, :killed, :idle,
        clock: :quiet,
        bounds: [max_spawns: 1]
      ),
      scenario("resolver", "global_resolver",
        nodes: [left: [:alice], right: [:bob]],
        clients: [
          alice: {Fix.GlobalResolver, :first, [{:pid, :bob}]},
          bob: {Fix.GlobalResolver, :second, []}
        ],
        keep_alive: [:alice, :bob],
        bounds: [max_spawns: 1]
      ),
      # the reports of a cut that the name servers of three nodes send
      three("third", "three_nodes", Fix.ThreeNodes, [:global_cut, :idle, :idle],
        connect_all: true
      )
    ]
  end

  test "each condition can be met where there is a step for it, and only there" do
    seen = same(inside() ++ between_nodes())
    met = seen |> Enum.map(&elem(&1, 0)) |> Enum.uniq()
    assert FairSteps.kinds() -- met == []

    # what is not certain: a cut, a timeout, the end of a budget, a node that stops
    for act <- ~w(run down fartimeout stall node_down), do: assert({"none", act} in seen, act)
  end

  # A new kind of step has to be put into GlaStepOf, or here with the reason why it
  # is not certain (or is no step). pg_again: whether a scope of :pg is asked twice is
  # up to the real ones.
  @not_certain ~w(init stall node_down node_up pg_again)

  test "GlaStepOf knows each act of the kernel" do
    [kernel, live] = for f <- ~w(GlaKernel.tla GlaLive.inc), do: File.read!("priv/tla/#{f}")
    [_, step_of] = String.split(live, "\nGlaStepOf(gla_any) ==\n")
    [step_of, _] = String.split(step_of, "[] OTHER")

    # act |-> "a", act |-> IF c THEN "a" ELSE "b", .act = "a" (a change), and the
    # operators that are given it
    written =
      Regex.scan(~r/act \|-> ([^,\]]*)|!\.act = ("\w+")|(?:GnSays\(|ctx,\s+)("\w+"), /, kernel)
      |> Enum.flat_map(fn [_ | texts] -> Regex.scan(~r/"(\w+)"/, Enum.join(texts)) end)
      |> Enum.map(&List.last/1)
      |> Enum.uniq()

    known = for [_, act] <- Regex.scan(~r/"(\w+)"/, step_of), do: act
    assert "gn_stuck" in written and "receive" in written and "gn_resolve" in written
    assert Enum.sort(written -- known) == Enum.sort(@not_certain)
  end

  # (the comparison itself: a kernel that is wrong, either way, for a process and
  # for :pg, and a step that GlaStepOf does not know)
  test "the comparison finds a difference" do
    monitors = one("control", "order_fixes", Fix.OrderFixes, :monitors, async_signals: true)
    pg = one("control_pg", "pg_monitor", Fix.PgMonitor, :member_dies)
    pg2 = two("control_pg2", "pg_monitor", Fix.PgMonitor, :watch, :join)

    for {what, s, from, to, text} <- [
          {:kernel, monitors, "GlaFree(p, gla_outs, ctx) ==\n",
           "GlaFree(p, gla_outs, ctx) == TRUE \\/\n", "can without a step"},
          {:kernel, monitors, "GlaCanRun(p) ==\n", "GlaCanRun(p) ==\n  /\\ mbox[p] = <<>>\n",
           "a step that cannot be"},
          {:kernel, pg2, "GlaCanPg(q) == halt = <<>> /\\ q \\in DOMAIN pgNet /\\ ~PgIdle(q)",
           "GlaCanPg(q) == FALSE", "a step that cannot be"},
          {:live, pg, " \\cup gla_if(\"pgforget\", GlaFairPgForget(0))", "", "but GlaStepOf"}
        ] do
      change = fn whole ->
        assert [_, _] = String.split(whole, from)
        String.replace(whole, from, to)
      end

      assert {:differs, raw} = FairSteps.compare(s, [{:limit, @limit}, {what, change}])
      [_, said] = String.split(raw, "GLA_DIFFERS", parts: 2)
      assert said =~ text
    end
  end
end
