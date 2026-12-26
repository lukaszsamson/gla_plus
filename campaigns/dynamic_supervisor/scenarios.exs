# The scenarios, as %{name => {number, scenario}}: the number is the one of
# "What was checked" in the README. check.exs adds async_signals:.
alias GlaPlus.Laws

ok = &{:ok, &1}
in_ = fn allowed -> Laws.result_in(:c1, allowed) end
in2 = fn allowed -> Laws.result_in(:c2, allowed) end
left = &Laws.live_workers/1
table = {DS.P, :table_right}
quiet_mail = [:no_stray_messages, :no_leftover_monitors, :no_leftover_timers]
sup = {:pid, :sup}
full = {:error, :max_children}

# the supervisor is there from the start; `fun` runs in c1
s = fn number, sup_opts, fun, args, opts ->
  opts = Map.new(opts)
  {more, opts} = Map.pop(opts, :more, [])

  {number,
   Map.merge(
     %{
       servers: [sup: {DynamicSupervisor, {DS.Sup, sup_opts, nil}}],
       clients: [c1: {DS.C, fun, [sup | args]}] ++ more,
       clock: :quiet
     },
     opts
   )}
end

# the supervisor is started by a client
own = fn number, clients, opts ->
  {number, Map.merge(%{clients: clients, clock: :quiet}, Map.new(opts))}
end

started_or = fn reasons ->
  [ok.(:started) | for(r <- reasons, do: ok.({:exited, r}))]
end

%{
  # 1
  start_vs_stop:
    s.(1, [], :start, [:idle],
      more: [c2: {DS.C, :stop, [sup]}],
      finally: [in_.(started_or.([:normal, :noproc])), in2.([ok.(:ok)]), left.(0)],
      cover_finally: [
        started: in_.([ok.(:started)]),
        cut_off: in_.([ok.({:exited, :normal})]),
        too_late: in_.([ok.({:exited, :noproc})])
      ]
    ),
  start_vs_stop_server:
    s.(1, [], :start, [{:server, :fine}],
      more: [c2: {DS.C, :stop, [sup]}],
      finally: [in_.(started_or.([:normal, :noproc])), in2.([ok.(:ok)]), left.(0)],
      cover_finally: [started: in_.([ok.(:started)])]
    ),
  start_vs_parent_normal:
    own.(1, [c1: {DS.C, :start_told, [:idle]}, c2: {DS.C, :parent, [{:pid, :c1}, :normal]}],
      finally: [in_.(started_or.([:normal, :noproc])), left.(0)],
      cover_finally: [started: in_.([ok.(:started)]), cut_off: in_.([ok.({:exited, :normal})])],
      exits: [c2: :normal]
    ),
  start_vs_parent_crash:
    own.(1, [c1: {DS.C, :start_told, [:stubborn]}, c2: {DS.C, :parent, [{:pid, :c1}, :boom]}],
      finally: [in_.(started_or.([:boom, :noproc])), left.(0)],
      cover_finally: [started: in_.([ok.(:started)]), cut_off: in_.([ok.({:exited, :boom})])],
      exits: [c2: :boom]
    ),
  start_vs_kill:
    s.(1, [], :start, [:idle],
      more: [c2: {DS.C, :kill, [sup]}],
      finally: [in_.(started_or.([:killed, :noproc])), left.(0)],
      cover_finally: [started: in_.([ok.(:started)]), cut_off: in_.([ok.({:exited, :killed})])],
      exits: [sup: :killed]
    ),
  # the supervisor is killed while it stops its child, at any moment
  stop_killed:
    s.(1, [], :start_and_stop, [],
      more: [c2: {DS.C, :kill, [sup]}],
      finally: [in_.([ok.(:ok), ok.(:exited)]), left.(0)],
      exits: [sup: :killed]
    ),
  stop_two: s.(1, [], :stop_two, [], finally: [in_.([ok.(:ok)]), left.(0)]),
  # a child unlinks and ends with :noproc while another one is dead already
  stop_noproc:
    s.(1, [], :start_for_stop, [{:pid, :c2}],
      more: [c2: {DS.C, :stop_on_go, [sup]}],
      finally: [in2.([ok.(:ok)]), left.(0)]
    ),

  # 2
  max_two:
    s.(2, [max_children: 1], :start, [:idle],
      more: [c2: {DS.C, :start, [sup, :idle]}],
      invariants: [Laws.live_workers(0..1)],
      cover: [one: Laws.live_workers(1)],
      finally: [{DS.P, :one_each, [ok.(:started), ok.(full)]}, left.(1), table]
    ),
  max_racing:
    s.(2, [max_children: 1], :start, [{:exit, :normal}, [restart: :temporary]],
      more: [c2: {DS.C, :start, [sup, :idle]}],
      invariants: [Laws.live_workers(0..1)],
      cover_finally: [
        both: {DS.P, :both_started},
        first_refused: in_.([ok.(full)]),
        second_refused: in2.([ok.(full)])
      ],
      finally: [{DS.P, :admitted}, table]
    ),
  # the caller has seen the :DOWN of the one child, and starts another
  max_after_down:
    s.(2, [max_children: 1], :replace, [:told, [restart: :temporary]],
      invariants: [Laws.live_workers(0..1)],
      finally: [in_.([ok.(:started)]), left.(1), table]
    ),
  # the caller's monitor said :noproc
  max_after_noproc:
    s.(2, [max_children: 1], :replace_noproc, [],
      invariants: [Laws.live_workers(0..1)],
      finally: [in_.([ok.(:started), ok.(:monitored_in_time)]), table],
      cover_finally: [noproc: in_.([ok.(:started)])]
    ),
  # a child that waits for its restart holds its place
  max_restarting:
    s.(2, [max_children: 1, max_restarts: 2], :replace, [:once, []],
      finally: [in_.([ok.(full), ok.({:exited, :shutdown}), ok.({:exited, :noproc})]), left.(0)],
      cover_finally: [refused: in_.([ok.(full)])],
      exits: [sup: :shutdown]
    ),
  # a permanent child that crashes keeps its place for the restart
  max_vs_restart:
    s.(2, [max_children: 1], :start_and_tell, [:told, [], {:pid, :c2}],
      more: [c2: {DS.C, :end_and_start, [sup]}],
      invariants: [Laws.live_workers(0..1)],
      finally: [in2.([ok.(full)]), {DS.P, :started, [2]}, left.(1), table]
    ),

  # 3
  restarts_permanent:
    s.(3, [max_restarts: 10], :restarts, [:permanent],
      finally: [in_.([ok.([:back, :back, :back, :back])]), left.(0), table]
    ),
  restarts_transient:
    s.(3, [max_restarts: 10], :restarts, [:transient],
      finally: [in_.([ok.([:gone, :gone, :gone, :back])]), left.(0), table]
    ),
  restarts_temporary:
    s.(3, [max_restarts: 10], :restarts, [:temporary],
      finally: [in_.([ok.([:gone, :gone, :gone, :gone])]), left.(0), table]
    ),
  # one child too many crashes: two starts of it, and the end of all
  intensity:
    s.(3, [max_restarts: 1], :crash_loop, [],
      finally: [
        in_.(
          for(
            r <- [:started, {:exited, :shutdown}, {:exited, :noproc}],
            do: ok.({:started, r})
          )
        ),
        Laws.result_in(:sup, [{:exit, :shutdown}]),
        {DS.P, :started, [3]},
        left.(0)
      ],
      exits: [sup: :shutdown]
    ),
  # a start while the supervisor gives up
  start_vs_give_up:
    s.(3, [max_restarts: 0], :start, [{:exit, :boom}],
      more: [c2: {DS.C, :start, [sup, :stubborn, [shutdown: :brutal_kill]]}],
      finally: [in2.(started_or.([:shutdown, :noproc])), left.(0)],
      cover_finally: [
        started: in2.([ok.(:started)]),
        cut_off: in2.([ok.({:exited, :shutdown})]),
        too_late: in2.([ok.({:exited, :noproc})])
      ],
      exits: [sup: :shutdown]
    ),
  intensity_apart:
    s.(3, [max_restarts: 1, max_seconds: 5], :crashes, [3, 6000],
      finally: [in_.([ok.(:survived)]), left.(1), table]
    ),
  # 1500 ms are more than max_seconds: 1
  intensity_rounded:
    s.(3, [max_restarts: 1, max_seconds: 1], :crashes, [2, 1500],
      finally: [in_.([ok.(:survived)]), left.(1), {DS.P, :started, [3]}],
      exits: [sup: :shutdown]
    ),

  # 4
  term_vs_crash:
    s.(4, [], :start_and_terminate, [:told, [], {:pid, :c2}],
      more: [c2: {DS.C, :end_child, [:boom]}],
      finally: [{DS.P, :terminated}, table],
      cover_finally: [
        ok: in_.([ok.(:ok)]),
        replaced: in_.([ok.({:error, :not_found})])
      ]
    ),
  term_vs_normal:
    s.(4, [], :start_and_terminate, [:told, [restart: :transient], {:pid, :c2}],
      more: [c2: {DS.C, :end_child, [:normal]}],
      finally: [in_.([ok.(:ok), ok.({:error, :not_found})]), left.(0), table],
      cover_finally: [ok: in_.([ok.(:ok)]), gone: in_.([ok.({:error, :not_found})])]
    ),
  term_twice:
    s.(4, [], :start_and_terminate, [:idle, [], {:pid, :c2}],
      more: [c2: {DS.C, :terminate_told, [sup]}],
      finally: [{DS.P, :one_each, [ok.(:ok), ok.({:error, :not_found})]}, left.(0), table]
    ),
  # the child's restart fails, and is tried again and again
  term_restarting:
    s.(4, [max_restarts: 2], :terminate_ended, [:once],
      finally: [
        in_.([ok.(:ok), ok.({:exited, :shutdown}), ok.({:exited, :noproc})]),
        {DS.P, :ended_for_good},
        left.(0)
      ],
      cover_finally: [ok: in_.([ok.(:ok)])],
      exits: [sup: :shutdown]
    ),
  # the child takes its link away and ends, against terminate_child
  term_unlinked:
    s.(4, [], :start_and_terminate, [{:unlinks_now, sup}, [], {:pid, :c2}],
      more: [c2: {DS.C, :nothing, []}],
      finally: [in_.([ok.(:ok)]), left.(0), table]
    ),
  # the reason the supervisor logs for a child that ended by itself
  term_report:
    own.(4, [c1: {DS.C, :reports, [{:pid, :c2}]}, c2: {DS.C, :end_child, [:boom]}],
      stubs: %{{DynamicSupervisor, :report_error, 5} => {DS.Stub, :report}},
      keep_alive: [:c1],
      finally: [
        in_.([ok.({:ok, :none}), ok.({:ok, :boom}), ok.({{:error, :not_found}, :boom})])
      ],
      cover_finally: [told: in_.([ok.({:ok, :boom})])]
    ),

  # 5
  bad_starts:
    s.(5, [], :bad_starts, [],
      finally: [
        in_.([ok.({[:ignore, {:error, :nope}, {:error, :boom}, :raised], 0})]),
        left.(0),
        table
      ]
    ),
  term_stubborn:
    s.(5, [], :start_terminate, [:stubborn, [shutdown: 10]],
      finally: [in_.([ok.(:ok)]), left.(0), table],
      checks: quiet_mail
    ),
  term_brutal:
    s.(5, [], :start_terminate, [:stubborn, [shutdown: :brutal_kill]],
      finally: [in_.([ok.(:ok)]), left.(0), table],
      checks: quiet_mail
    ),
  # the child needs as long as it is given (clock: true: either comes first)
  term_slow:
    s.(5, [], :start_terminate, [:slow, [shutdown: 10]],
      clock: true,
      finally: [in_.([ok.(:ok)]), left.(0), table],
      checks: quiet_mail
    ),
  term_slow_two:
    s.(5, [], :terminate_two, [:slow, [shutdown: 10]],
      finally: [in_.([ok.({:ok, :ok})]), left.(0), table],
      checks: quiet_mail
    ),
  # the same, and time may pass at any moment: a timer that has fired just
  # as its child ended (without the checks of the mailbox, to see what a timer
  # left behind does)
  term_slow_two_race:
    s.(5, [], :terminate_two, [:slow, [shutdown: 10]],
      clock: true,
      finally: [in_.([ok.({:ok, :ok})]), left.(0), table]
    ),

  # 6
  look_starts:
    s.(6, [], :start_two, [],
      more: [c2: {DS.C, :look, [sup]}],
      finally: [{DS.P, :seen}, left.(2), table],
      cover_finally: [
        none: {DS.P, :observed, [0, 0]},
        between: {DS.P, :observed, [0, 1]},
        both: {DS.P, :observed, [2, 2]}
      ]
    ),
  look_after_end: s.(6, [], :look_after_end, [], finally: [in_.([ok.(:gone)]), left.(0), table]),
  look_after_noproc:
    s.(6, [], :look_after_noproc, [],
      finally: [in_.([ok.(0), ok.(:monitored_in_time)]), left.(0), table],
      cover_finally: [noproc: in_.([ok.(0)])]
    ),
  look_restarting:
    s.(6, [max_restarts: 2], :look_restarting, [],
      finally: [
        in_.([
          ok.({[:restarting], 1, 0}),
          ok.({:exited, :shutdown}),
          ok.({:exited, :noproc})
        ]),
        left.(0)
      ],
      cover_finally: [restarting: in_.([ok.({[:restarting], 1, 0})])],
      exits: [sup: :shutdown]
    )
}
