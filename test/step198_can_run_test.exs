defmodule GlaPlus.Step198CanRunTest do
  @moduledoc """
  A guard against drift (step 198): `GlaCanRun`, `GlaCutNext` and `GlaCanPg` of
  the kernel state by hand when a step can be taken. In every state of the
  programs below they are compared with TLC's `ENABLED` of that step
  (test/support/can_run.ex says why). The programs are those of other
  tests, chosen for what they use of the kernel.

  To add one: a scenario whose comparison ends in some seconds, with `same/1`.
  TLC does not get to an end with `ENABLED` where a step has much code (tasks,
  supervisors, `Registry`, `:global.trans/2`): use `same/2` with `:steps` there.
  """
  use ExUnit.Case, async: false
  alias GlaPlus.CanRun

  @moduletag :tlc
  @moduletag :full
  @moduletag timeout: 900_000
  # seconds for one comparison
  @limit 60

  defp scenario(name, file, opts) do
    {bounds, opts} = Keyword.pop(opts, :bounds, [])

    Map.merge(
      %{
        name: "can_run_" <> name,
        files: ["test/fixtures/#{file}.ex"],
        bounds: Map.merge(%{min_int: -100, max_int: 10_000, max_spawns: 5}, Map.new(bounds)),
        allow_crash: true,
        timeout: 200
      },
      Map.new(opts)
    )
  end

  # one process
  defp one(name, file, mod, fun, opts \\ []) do
    scenario(name, file, [clients: [c1: {mod, fun, []}], keep_alive: [:c1]] ++ opts)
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

  # ... of three
  defp three(name, funs) do
    names = [:alice, :bob, :carol]

    scenario(name, "three_nodes",
      nodes: [a: [:alice], b: [:bob], c: [:carol]],
      clients:
        for {who, fun} <- Enum.zip(names, funs) do
          {who, {Fix.ThreeNodes, fun, for(other <- names -- [who], do: {:pid, other})}}
        end,
      keep_alive: names
    )
  end

  defp same(scenarios, how \\ :enabled) do
    for scenario <- scenarios do
      case CanRun.compare(scenario, how, @limit) do
        {:ok, states} -> assert states > 1, scenario.name
        {:differs, text} -> flunk("#{scenario.name} differs:\n" <> text)
        other -> flunk("#{scenario.name}: #{inspect(other)}")
      end
    end
  end

  defp rest(name, server, fun, args, opts \\ []) do
    scenario(
      "rest_" <> name,
      "gs_rest",
      [servers: [s1: server], clients: [c1: {elem(server, 0), fun, args}]] ++ opts
    )
  end

  test "GenServer: call, cast, info, continue, stop, timeouts" do
    s1 = [{:pid, :s1}]
    c1 = {:pid, :c1}

    same([
      rest("call_timeout", {Fix.Rest.Slow, 0}, :bump_with_timeout, s1,
        bounds: [max_call_timeouts: 1]
      ),
      rest("continue", {Fix.Rest.Cont, c1}, :cast_ping_log, s1),
      rest("stop", {Fix.Rest.Term, c1}, :stop_by_call, s1),
      rest("idle", {Fix.Rest.Idle, c1}, :bump_then_wait, s1, timer_budgets: %{idle: 1}),
      scenario("ticker", "eventually",
        servers: [server: {Fix.Eventually.Server, :answers}],
        clients: [
          alice: {Fix.Eventually, :ask, [{:pid, :server}]},
          tim: {Fix.Eventually, :ticker, []}
        ]
      )
    ])
  end

  test "gen_statem: postpone, state enter, timeouts" do
    fsm = [{:pid, :fsm}]

    same([
      scenario("door", "statem",
        statems: [fsm: {Fix.Door, 42}],
        clients: [c1: {Fix.StatemClient, :enter, fsm}, c2: {Fix.StatemClient, :unlock, fsm}]
      ),
      scenario("light", "statem",
        statems: [fsm: {Fix.Light, nil}],
        clients: [c1: {Fix.StatemClient, :on_and_look, fsm}]
      ),
      one("enter_light", "enter", Fix.Enter, :light, clock: :quiet),
      one("enter_one", "enter", Fix.Enter, :one, clock: :quiet),
      one("statem_named", "dyn_statem", Fix.DynSm, :named, clock: :quiet)
    ])
  end

  test "receive with after, and timers with a clock" do
    echo = [servers: [echo: {Fix.Echo, nil}]]
    clock = [bounds: [max_timer_fires: 2, max_call_timeouts: 1]]

    same([
      scenario(
        "receive_after",
        "receive",
        echo ++ [clients: [c1: {Fix.Receiver, :with_timeout, [{:pid, :echo}]}]]
      ),
      scenario("receive_poll", "receive", echo ++ [clients: [c1: {Fix.Receiver, :poll, []}]]),
      one("clock_timers", "clock", Fix.Clock, :two_timers, [clock: true] ++ clock),
      one("clock_after", "clock", Fix.Clock, :after_and_timer, [clock: true] ++ clock),
      one("clock_deadline", "clock", Fix.Clock, :deadline, [clock: :quiet] ++ clock),
      scenario(
        "clock_call",
        "clock",
        [
          servers: [s1: {Fix.Clock.Srv, nil}],
          clients: [c1: {Fix.Clock, :call_times_out, [{:pid, :s1}]}],
          clock: :quiet
        ] ++ clock
      )
    ])
  end

  test "links, monitors and exits" do
    life = fn name, mode, fun ->
      scenario("life_" <> name, "lifecycle",
        servers: [watcher: {Fix.Watcher, mode}, worker: {Fix.Worker, nil}],
        clients: [c1: {Fix.LifecycleClient, fun, [{:pid, :watcher}, {:pid, :worker}]}]
      )
    end

    same([
      life.("link", :link, :watch_then_crash),
      life.("trap", :trap, :watch_then_stop),
      life.("monitor", :monitor, :crash_then_watch),
      one("spawn_monitored", "spawn", Fix.Spawn, :monitored),
      scenario("unlink", "link_signals",
        clients: [
          alice: {Fix.LinkSignals, :change, [{:pid, :bob}, :unlink]},
          bob: {Fix.LinkSignals, :inspect_link, []}
        ],
        keep_alive: [:alice, :bob]
      )
    ])
  end

  # (messages inside a node on their way too: step 200)
  test "with async_signals: :all" do
    all = [async_signals: :all]
    s1 = [{:pid, :s1}]
    c1 = {:pid, :c1}

    same([
      one("all_relay", "local_messages", Fix.LocalMessages, :relay, all),
      one("all_exit", "local_messages", Fix.LocalMessages, :exit_other, all),
      one("all_stop_call", "local_messages", Fix.LocalMessages.Server, :stop_call, all),
      one("all_monitors", "order_fixes", Fix.OrderFixes, :monitors, all),
      one("all_start", "startsrv", Fix.Start, :named, all),
      rest(
        "all_timeout",
        {Fix.Rest.Slow, 0},
        :bump_with_timeout,
        s1,
        [bounds: [max_call_timeouts: 1]] ++ all
      ),
      rest("all_stop", {Fix.Rest.Term, c1}, :stop_by_call, s1, all),
      scenario(
        "all_door",
        "statem",
        [
          statems: [fsm: {Fix.Door, 42}],
          clients: [
            c1: {Fix.StatemClient, :enter, [{:pid, :fsm}]},
            c2: {Fix.StatemClient, :unlock, [{:pid, :fsm}]}
          ]
        ] ++ all
      )
    ])

    same([one("all_task", "task", Fix.Task, :two, all)], :steps)
  end

  # (GlaCanRun said that a process can go on whose next step asks about a
  # process that it has just sent a signal to: the step waits for it)
  test "with async_signals: a query waits for the signals before it" do
    async = [async_signals: true]

    same([
      one("async_monitors", "order_fixes", Fix.OrderFixes, :monitors, async),
      one(
        "async_table",
        "order_fixes",
        Fix.OrderFixes,
        :table_after_call,
        [shared_ets: true] ++ async
      ),
      one(
        "async_heir",
        "order_fixes",
        Fix.OrderFixes,
        :heir_behind,
        [shared_ets: true] ++ async
      ),
      one(
        "async_links",
        "link_signals",
        Fix.LinkSignals,
        :repeated_links,
        [bounds: [max_mailbox: 1]] ++ async
      ),
      one("async_tags", "order_fixes", Fix.OrderFixes, :tags, async)
    ])
  end

  test "processes started during the run" do
    same([
      one("task_async", "task", Fix.Task, :async),
      one("start_named", "startsrv", Fix.Start, :named),
      one("start_use_it", "startsrv", Fix.Start, :use_it)
    ])
  end

  test "shared tables, :pg" do
    pair = fn name, left, right ->
      scenario("ets_" <> name, "shared_ets",
        clients: [c1: {Fix.ShEts, left, [{:pid, :c2}]}, c2: right],
        shared_ets: true
      )
    end

    same([
      pair.("bump", :bump_owner, {Fix.ShEts, :bump_other, [{:pid, :c1}]}),
      pair.("heir", :short_lived, {Fix.ShEts, :heir, []}),
      one("pg", "models", Fix.Mod, :pg),
      two("pg_nodes", "pg_monitor", Fix.PgMonitor, :watch, :join)
    ])
  end

  test "two and three nodes, a cut, :global" do
    same([
      two("call", "remote_call", Fix.RemoteCall, :asks_again, :serves),
      two("cut", "late_lookup", Fix.LateLookup, :watches_dead_cut, :sends_dead),
      two("cut_async", "late_lookup", Fix.LateLookup, :watches_dead_cut, :sends_dead,
        async_signals: true
      ),
      two("cut_call", "monitor_on_its_way", Fix.MonitorOnItsWay, :calls_cut, :serves,
        async_signals: true
      ),
      two("restart", "node_restart", Fix.NodeRestart, :watch, :named),
      three("ring", [:ring_a, :ring_b, :ring_c]),
      three("three_cut", [:cut_a, :cut_b, :cut_c]),
      two("global", "global_races", Fix.GlobalRaces, :asked, :starts_statem)
    ])
  end

  test "much code in a step: tasks, supervisors, Registry, :global" do
    quiet = [clock: :quiet]

    same(
      [
        one("task_two", "task", Fix.Task, :two),
        one("task_crash", "task", Fix.Task, :crash_trapped),
        one("task_supervised", "task", Fix.Task, :supervised, quiet),
        one("tasks_async", "task_fixes", Fix.TaskFixes, :await_many, async_signals: true),
        one("sup_erl", "sup", Fix.Sup, :erl, quiet),
        one("sup_restart", "sup", Fix.Sup, :restart, quiet),
        one("sup_elixir", "sup", Fix.Sup, :elixir, quiet),
        one("statem_supervised", "dyn_statem", Fix.DynSm, :supervised, quiet),
        one("registry", "models", Fix.Mod, :registry),
        one("registry_via", "models", Fix.Mod, :via_name),
        one("registry_down", "models", Fix.Mod, :registry_down),
        three("global_trans", [:global_trans, :global_try, :global_try]),
        three("global_apart", [:global_apart, :idle, :idle])
      ],
      :steps
    )
  end

  # (the comparison itself: a kernel whose GlaCanRun is wrong either way)
  test "both ways find a difference" do
    s = one("control", "order_fixes", Fix.OrderFixes, :monitors, async_signals: true)

    for {from, to} <- [
          {"GlaFree(p, gla_outs, ctx) ==\n", "GlaFree(p, gla_outs, ctx) == TRUE \\/\n"},
          {"GlaCanRun(p) ==\n", "GlaCanRun(p) ==\n  /\\ mbox[p] = <<>>\n"}
        ],
        how <- [:enabled, :steps] do
      change = fn kernel ->
        assert [_, _] = String.split(kernel, from)
        String.replace(kernel, from, to)
      end

      assert {:differs, _} = CanRun.compare(s, how, @limit, change)
    end
  end
end
