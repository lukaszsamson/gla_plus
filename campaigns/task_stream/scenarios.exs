# The scenarios, as %{name => {property, scenario}}. check.exs adds
# task_stream: and async_signals:.
alias GlaPlus.Laws

inf = :infinity
ok = &{:ok, &1}
trace_exit = fn reason, timeout -> {:exit, {reason, {Task.Supervised, :stream, [timeout]}}} end

in_ = fn allowed -> Laws.result_in(:c1, allowed) end
left = &Laws.live_workers/1
at_most = fn skip, n -> Laws.live_workers(0..n, skip: skip) end
two = fn skip -> [two_at_once: Laws.live_workers(2, skip: skip)] end
# (:no_leftover_processes is left.(0); with a supervisor left.(1))
clean = [:no_stray_messages, :no_leftover_monitors, :no_leftover_timers]
# a supervisor monitors nobody, but its unlinked owner's mailbox is what counts
base = %{keep_alive: [:c1], clock: :quiet}

s = fn property, fun, args, opts ->
  {property, Map.merge(base, Map.merge(%{clients: [c1: {TS.C, fun, args}]}, Map.new(opts)))}
end

# c1 and a process that kills somebody at any moment
k = fn property, fun, args, killer, opts ->
  clients = [c1: {TS.C, fun, args}, killer: killer]
  {property, Map.merge(base, Map.merge(%{clients: clients}, Map.new(opts)))}
end

perms = fn list ->
  for a <- list, b <- list -- [a], c <- list -- [a, b], do: {:ok, [a, b, c]}
end

owner = fn reason -> {TS.C, :kill, [{:pid, :c1}, reason]} end
helper = {TS.C, :kill_helper, []}
killer = {:pid, :killer}
kill = [on_timeout: :kill_task]

%{
  # 1, 2
  ordered3:
    s.(1, :ordered3, [],
      invariants: [at_most.(1, 2)],
      cover: two.(1),
      finally: [in_.([ok.(ok: 2, ok: 4, ok: 6)]), left.(0)],
      checks: clean
    ),
  unordered3:
    s.(1, :unordered3, [],
      invariants: [at_most.(1, 2)],
      cover: two.(1),
      cover_finally: [swapped: in_.([ok.(ok: 4, ok: 2, ok: 6)])],
      finally: [in_.(perms.(ok: 2, ok: 4, ok: 6)), left.(0)],
      checks: clean
    ),
  crash_trapping:
    s.(1, :crash, [true],
      finally: [in_.([ok.(exit: :boom, ok: 2)]), left.(0)],
      checks: clean
    ),
  crash_linked: s.(1, :crash, [false], finally: [in_.([{:exit, :boom}]), left.(0)]),
  nolink_crash:
    s.(1, :nolink_crash, [],
      finally: [in_.([ok.(exit: :boom, ok: 2)]), left.(1)],
      checks: [:no_stray_messages]
    ),
  nolink3:
    s.(2, :nolink3, [],
      invariants: [at_most.(2, 2)],
      cover: two.(2),
      finally: [in_.([ok.(ok: 2, ok: 4, ok: 6)]), left.(1)],
      checks: [:no_stray_messages]
    ),
  four:
    s.(2, :four, [true],
      invariants: [at_most.(1, 2)],
      cover: two.(1),
      finally: [in_.([ok.(ok: 1, ok: 2, ok: 3, ok: 4)]), left.(0)],
      checks: clean
    ),
  four_unordered:
    s.(2, :four, [false],
      invariants: [at_most.(1, 2)],
      cover: two.(1),
      finally: [{TS.P, :four_values}, left.(0)],
      checks: clean
    ),
  kill_replace:
    s.(2, :kill_replace, [],
      invariants: [{TS.P, :one_task}],
      finally: [in_.([ok.(exit: :timeout, exit: :timeout)]), left.(0)],
      checks: clean
    ),

  # 3 (clock: true: time may pass at any moment, so an answer races with
  # the time)
  race1_kill:
    s.(3, :race, [[1], kill],
      clock: true,
      cover_finally: [
        answered: in_.([ok.(ok: 1)]),
        timed_out: in_.([ok.(exit: :timeout)])
      ],
      finally: [in_.([ok.(ok: 1), ok.(exit: :timeout)]), left.(0)],
      checks: clean
    ),
  race2_kill:
    s.(3, :race, [[1, 2], kill],
      clock: true,
      finally: [
        in_.(
          for a <- [{:ok, 1}, {:exit, :timeout}], b <- [{:ok, 2}, {:exit, :timeout}] do
            {:ok, [a, b]}
          end
        ),
        left.(0)
      ],
      checks: clean
    ),
  race1_exit:
    s.(3, :race, [[1], []],
      clock: true,
      cover_finally: [timed_out: in_.([trace_exit.(:timeout, 2)])],
      finally: [in_.([ok.(ok: 1), trace_exit.(:timeout, 2)]), left.(0)]
    ),
  race1_nolink:
    s.(3, :race_nolink, [[1], kill],
      clock: true,
      # (a task under a supervisor waits 5000 ms for its work)
      bounds: %{max_int: 10_010},
      # (:noproc: 5000 ms went by, and the task gave up, before the helper
      # monitored it)
      finally: [in_.([ok.(ok: 1), ok.(exit: :timeout), ok.(exit: :noproc)]), left.(1)],
      checks: [:no_stray_messages]
    ),
  hang_kill:
    s.(3, :hang1, [kill],
      finally: [in_.([ok.(exit: :timeout, ok: 2)]), left.(0)],
      checks: clean
    ),
  hang_kill_zip:
    s.(6, :hang1, [[zip_input_on_exit: true] ++ kill],
      finally: [in_.([ok.(exit: {1, :timeout}, ok: 2)]), left.(0)],
      checks: clean
    ),
  hang_exit: s.(3, :hang1, [[]], finally: [in_.([trace_exit.(:timeout, 10)]), left.(0)]),
  timeout_caught_left:
    s.(3, :hang2_caught, [],
      finally: [in_.([ok.({:caught, Task.Supervised, :stream})]), left.(0)]
    ),
  timeout_caught_mail:
    s.(3, :hang2_caught, [],
      finally: [in_.([ok.({:caught, Task.Supervised, :stream})])],
      checks: [:no_stray_messages]
    ),
  # as above, and then the caller ends with :normal
  timeout_caught_ends:
    s.(5, :hang2_caught, [],
      keep_alive: [],
      finally: [in_.([ok.({:caught, Task.Supervised, :stream})]), left.(0)]
    ),

  # 4
  take1: s.(4, :take1, [], finally: [in_.([ok.(ok: 1)]), left.(0)], checks: clean),
  # a timer of the hanging task is pending when the stream is closed
  take1_timer: s.(4, :take1_timer, [], finally: [in_.([ok.(ok: 1)]), left.(0)], checks: clean),
  take1_racing: s.(4, :take1_racing, [], finally: [in_.([ok.(ok: 1)]), left.(0)], checks: clean),
  take1_nolink:
    s.(4, :take1_nolink, [],
      finally: [in_.([ok.(ok: 1)]), left.(1)],
      checks: [:no_stray_messages]
    ),
  stream_take1: s.(4, :stream_take1, [], finally: [in_.([ok.(ok: 1)]), left.(0)], checks: clean),
  consumer_raises:
    s.(4, :consumer_raises, [true], finally: [in_.([ok.(:caught)]), left.(0)], checks: clean),
  consumer_raises_unordered:
    s.(4, :consumer_raises, [false], finally: [in_.([ok.(:caught)]), left.(0)], checks: clean),
  input_raises:
    s.(4, :input_raises, [], finally: [in_.([ok.(:caught)]), left.(0)], checks: clean),
  suspended_halted:
    s.(4, :suspended_halted, [], finally: [in_.([ok.(ok: 1)]), left.(0)], checks: clean),

  # 5
  # a stream dropped while suspended, by a process that then ends normally
  suspended_owner_ends:
    s.(5, :suspended_dropped, [], keep_alive: [], finally: [in_.([ok.(ok: 1)]), left.(0)]),
  owner_killed:
    k.(5, :owner_linked, [], owner.(:kill), finally: [in_.([{:exit, :killed}]), left.(0)]),
  owner_shutdown:
    k.(5, :owner_linked, [], owner.(:shutdown), finally: [in_.([{:exit, :shutdown}]), left.(0)]),
  owner_killed_sup_link:
    k.(5, :owner_sup, [:link], owner.(:kill),
      finally: [{TS.P, :sup_only}],
      caller_exits: [c1: :killed]
    ),
  # must fail: a task of _nolink outlives its owner
  owner_killed_nolink:
    k.(5, :owner_sup, [:nolink], owner.(:kill),
      finally: [{TS.P, :sup_only}],
      caller_exits: [c1: :killed]
    ),
  owner_killed_nolink_timeout:
    k.(5, :owner_nolink_timeout, [], owner.(:kill),
      finally: [{TS.P, :sup_only}],
      caller_exits: [c1: :killed]
    ),
  helper_killed:
    k.(5, :helper_linked, [killer, [timeout: inf]], helper,
      finally: [in_.([ok.({:exited, :killed})]), left.(0)],
      checks: clean
    ),
  # time passes while the helper unlinks and kills; it may be killed there
  helper_killed_timeout:
    k.(5, :helper_linked, [killer, [timeout: 2] ++ kill], helper,
      clock: true,
      cover_finally: [
        killed: in_.([ok.({:exited, :killed})]),
        in_time: in_.([ok.(exit: :timeout)])
      ],
      finally: [
        in_.([
          ok.({:exited, :killed}),
          ok.(exit: :timeout)
        ]),
        left.(0)
      ]
    ),
  helper_killed_sup_link:
    k.(5, :helper_sup, [killer, :link, [timeout: inf]], helper,
      finally: [in_.([ok.({:exited, :killed})]), left.(1)]
    ),
  # must fail: as owner_killed_nolink, and here the owner lives on
  helper_killed_nolink:
    k.(5, :helper_sup, [killer, :nolink, [timeout: inf]], helper,
      finally: [in_.([ok.({:exited, :killed})]), left.(1)]
    ),

  # 6
  # (sup_dies: the helper ends with {reason, {GenServer, :call, _}}, which
  # expect_exit cannot name)
  max_children:
    s.(6, :max_children, [],
      finally: [in_.([ok.(:raised), ok.(ok: 1, ok: 2)]), left.(1)],
      checks: [:no_stray_messages]
    ),
  max_children_hanging:
    s.(6, :max_children_hanging, [],
      finally: [in_.([ok.(:raised)]), left.(1)],
      checks: [:no_stray_messages]
    ),
  sup_dies:
    k.(6, :sup_dies, [killer, :nolink], helper,
      allow_crash: true,
      finally: [{TS.P, :sup_death}, left.(0)]
    ),
  sup_dies_link:
    k.(6, :sup_dies, [killer, :link], helper,
      allow_crash: true,
      finally: [{TS.P, :sup_death}, left.(0)]
    ),
  zip_crash:
    s.(6, :zip_crash, [],
      finally: [in_.([ok.(exit: {1, :boom}, ok: 2)]), left.(0)],
      checks: clean
    ),

  # 7
  foreign_down:
    s.(7, :foreign_one, [:down], finally: [in_.([ok.(ok: 1)]), left.(0)], checks: clean),
  foreign_exit:
    s.(7, :foreign_one, [:exit], finally: [in_.([ok.(ok: 1)]), left.(0)], checks: clean),
  foreign: s.(7, :foreign, [], finally: [in_.([ok.(ok: 1, ok: 2)]), left.(0)], checks: clean)
}
