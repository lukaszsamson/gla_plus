# The scenarios, as %{name => {number, scenario}}: the number is the one of
# "What was checked" in the README. check.exs adds async_signals:.
alias GlaPlus.Laws

ok = &{:ok, &1}
in_ = fn allowed -> Laws.result_in(:c1, allowed) end
in2 = fn allowed -> Laws.result_in(:c2, allowed) end
sup_in = fn allowed -> Laws.result_in(:sup, allowed) end
left = &Laws.live_workers/1
sup = {:pid, :sup}
gone = [ok.({:exited, :shutdown}), ok.({:exited, :noproc})]
gave_up = {:exit, :shutdown}
in_order = {SV.P, :in_order}
table = {SV.P, :table_right}
all_run = {SV.P, :all_running}

start = fn
  id, {:flaky, n} -> {SV.C, :flaky, [id, n]}
  _, :broken -> {SV.C, :broken, []}
  _, kind -> {SV.C, :child, [kind]}
end

kid = fn id, kind, opts ->
  Map.merge(%{id: id, start: start.(id, kind), restart: :permanent}, Map.new(opts))
end

a = kid.(:ca, :told, [])
b = kid.(:cb, :told, [])
c = kid.(:cc, :told, [])
idle = fn id -> kid.(id, :idle, []) end
flaky = fn id, n -> kid.(id, {:flaky, n}, []) end
sig = fn id, opts -> kid.(id, :told, [significant: true] ++ opts) end

# the supervisor and its children are there from the start
s = fn number, sup_opts, children, clients, opts ->
  {number,
   Map.merge(
     %{
       servers: [sup: {:supervisor, {:self, SV.Sup, {sup_opts, children}}}],
       clients: clients,
       clock: :quiet
     },
     Map.new(opts)
   )}
end

own = fn number, clients, opts ->
  {number, Map.merge(%{clients: clients, clock: :quiet}, Map.new(opts))}
end

c1 = fn fun, args -> [c1: {SV.C, fun, [sup | args]}] end
c2 = fn fun, args -> [c2: {SV.C, fun, [sup | args]}] end

# 1: n crashes with max_restarts: 1, for one strategy
within = fn strategy, children, id, starts ->
  s.(1, [strategy: strategy, max_restarts: 1], children, c1.(:crashes, [id, 1, 0]),
    finally: [
      in_.([ok.(:survived)]),
      sup_in.([:running]),
      {SV.P, :started, [starts]},
      left.(length(children)),
      all_run,
      if(strategy == :one_for_one, do: table, else: in_order)
    ]
  )
end

exceeded = fn strategy, children, id, starts ->
  s.(1, [strategy: strategy, max_restarts: 1], children, c1.(:crashes, [id, 2, 0]),
    finally: [in_.(gone), sup_in.([gave_up]), {SV.P, :started, [starts]}, left.(0)],
    exits: [sup: :shutdown]
  )
end

%{
  # 1
  within_one: within.(:one_for_one, [a, idle.(:cb)], :ca, 3),
  within_all: within.(:one_for_all, [idle.(:ca), b], :cb, 4),
  within_rest: within.(:rest_for_one, [idle.(:ca), b, idle.(:cc)], :cb, 5),
  exceeded_one: exceeded.(:one_for_one, [a, idle.(:cb)], :ca, 3),
  exceeded_all: exceeded.(:one_for_all, [idle.(:ca), b], :cb, 4),
  exceeded_rest: exceeded.(:rest_for_one, [idle.(:ca), b, idle.(:cc)], :cb, 5),
  # one crash and two failed starts are three restarts
  failed_starts_count:
    s.(1, [strategy: :one_for_one, max_restarts: 3], [flaky.(:ca, 2)], c1.(:crashes, [:ca, 1, 0]),
      finally: [in_.([ok.(:survived)]), sup_in.([:running]), left.(1), table]
    ),
  failed_starts_exceed:
    s.(
      1,
      [strategy: :one_for_one, max_restarts: 2],
      [flaky.(:ca, 2), idle.(:cb)],
      c1.(:crashes, [:ca, 1, 0]),
      finally: [in_.(gone), sup_in.([gave_up]), {SV.P, :started, [2]}, left.(0)],
      exits: [sup: :shutdown]
    ),
  crashes_apart:
    s.(
      1,
      [strategy: :one_for_one, max_restarts: 1, max_seconds: 5],
      [a],
      c1.(:crashes, [:ca, 3, 6000]),
      finally: [in_.([ok.(:survived)]), sup_in.([:running]), left.(1), table]
    ),
  # 1500 ms are more than max_seconds: 1
  crashes_rounded:
    s.(
      1,
      [strategy: :one_for_one, max_restarts: 1, max_seconds: 1],
      [a],
      c1.(:crashes, [:ca, 2, 1500]),
      finally: [in_.([ok.(:survived)]), sup_in.([:running])],
      exits: [sup: :shutdown]
    ),

  # 2
  stop_order:
    s.(2, [strategy: :one_for_one], [idle.(:ca), idle.(:cb), idle.(:cc)], c1.(:stop, []),
      lifecycle: true,
      finally: [in_.([ok.(:ok)]), left.(0), {SV.P, :exits_are, [[3, 2, 1]]}]
    ),
  # the middle child needs as long as it is given, the last one is killed
  stop_slow:
    s.(
      2,
      [strategy: :one_for_one],
      [
        idle.(:ca),
        kid.(:cb, {:slow, 10}, shutdown: 10),
        kid.(:cc, :stubborn, shutdown: :brutal_kill)
      ],
      c1.(:stop, []),
      clock: true,
      lifecycle: true,
      finally: [
        in_.([ok.(:ok)]),
        left.(0),
        {SV.P, :exits_are, [[3, 2, 1]]},
        {SV.P, :ended_with, [3, :killed]}
      ],
      cover_finally: [
        in_time: {SV.P, :ended_with, [2, :shutdown]},
        killed: {SV.P, :ended_with, [2, :killed]}
      ]
    ),
  stop_stubborn:
    s.(
      2,
      [strategy: :one_for_one],
      [idle.(:ca), kid.(:cb, :stubborn, shutdown: 10)],
      c1.(:stop, []),
      lifecycle: true,
      finally: [in_.([ok.(:ok)]), left.(0), {SV.P, :exits_are, [[2, 1]]}],
      # (it may be told to stop before it traps exits)
      cover_finally: [killed: {SV.P, :ended_with, [2, :killed]}]
    ),
  # :infinity waits, however long it takes
  stop_infinity:
    s.(
      2,
      [strategy: :one_for_one],
      [idle.(:ca), kid.(:cb, {:slow, 6000}, shutdown: :infinity)],
      c1.(:stop, []),
      clock: true,
      lifecycle: true,
      finally: [
        in_.([ok.(:ok)]),
        left.(0),
        {SV.P, :exits_are, [[2, 1]]},
        {SV.P, :ended_with, [2, :shutdown]}
      ]
    ),
  # a child ends by itself at any moment of the stop
  stop_vs_exit:
    s.(
      2,
      [strategy: :one_for_one],
      [idle.(:ca), kid.(:cb, :told, restart: :temporary), idle.(:cc)],
      c1.(:stop, []) ++ c2.(:tell, [:cb, :boom]),
      lifecycle: true,
      finally: [
        in_.([ok.(:ok)]),
        in2.([ok.(:told), ok.({:exited, :normal}), ok.({:exited, :noproc})]),
        left.(0),
        {SV.P, :exits_in, [[[3, 2, 1], [2, 3, 1]]]}
      ],
      cover_finally: [
        by_itself: {SV.P, :ended_with, [2, :boom]},
        stopped: {SV.P, :ended_with, [2, :shutdown]}
      ]
    ),
  stop_killed:
    s.(
      2,
      [strategy: :one_for_one],
      [idle.(:ca), idle.(:cb)],
      [c1: {SV.C, :kill, [sup]}, c2: {SV.C, :call_stop, [sup]}],
      finally: [left.(0)],
      cover_finally: [killed: sup_in.([{:exit, :killed}])],
      exits: [sup: :killed]
    ),
  parent_ends:
    own.(2, [c1: {SV.C, :parent, [[strategy: :one_for_one], [idle.(:ca), idle.(:cb)], :normal]}],
      finally: [left.(0), {SV.P, :started, [3]}],
      exits: [c1: :normal]
    ),
  start_fails:
    own.(
      2,
      [
        c1:
          {SV.C, :start_link,
           [
             [strategy: :one_for_one],
             [kid.(:ca, :stubborn, shutdown: :brutal_kill), kid.(:cb, :broken, []), idle.(:cc)]
           ]}
      ],
      finally: [in_.([ok.({:failed, :cb, :nope})]), left.(0), {SV.P, :started, [2]}]
    ),

  # 3
  all_order:
    s.(3, [strategy: :one_for_all], [idle.(:ca), b, idle.(:cc)], c1.(:crashes, [:cb, 1, 0]),
      lifecycle: true,
      invariants: [Laws.live_workers(0..3)],
      finally: [
        {SV.P, :exits_are, [[2, 3, 1]]},
        {SV.P, :started, [6]},
        left.(3),
        in_order,
        all_run
      ]
    ),
  rest_order:
    s.(3, [strategy: :rest_for_one], [a, idle.(:cb), idle.(:cc)], c1.(:crashes, [:ca, 1, 0]),
      lifecycle: true,
      invariants: [Laws.live_workers(0..3)],
      finally: [
        {SV.P, :exits_are, [[1, 3, 2]]},
        {SV.P, :started, [6]},
        left.(3),
        in_order,
        all_run
      ]
    ),
  # two children end at once: for one_for_all that is one restart
  all_two_deaths:
    s.(3, [strategy: :one_for_all, max_restarts: 1], [a, b], c1.(:both, [:ca, :cb, :boom, :boom]),
      invariants: [Laws.live_workers(0..2)],
      finally: [sup_in.([:running]), {SV.P, :started, [4]}, left.(2), in_order, all_run]
    ),
  # for rest_for_one it is one restart or two
  rest_two_deaths:
    s.(
      3,
      [strategy: :rest_for_one, max_restarts: 1],
      [a, b],
      c1.(:both, [:ca, :cb, :boom, :boom]),
      invariants: [Laws.live_workers(0..2)],
      finally: [sup_in.([:running]), left.(2), in_order, all_run],
      exits: [sup: :shutdown]
    ),
  rest_two_deaths_enough:
    s.(
      3,
      [strategy: :rest_for_one, max_restarts: 2],
      [a, b],
      c1.(:both, [:ca, :cb, :boom, :boom]),
      invariants: [Laws.live_workers(0..2)],
      finally: [sup_in.([:running]), left.(2), in_order, all_run],
      cover_finally: [one: {SV.P, :started, [4]}, two: {SV.P, :started, [5]}]
    ),
  # the restart of b fails once; a ends meanwhile
  all_death_while_restarting:
    s.(
      3,
      [strategy: :one_for_all, max_restarts: 5],
      [a, flaky.(:cb, 1), idle.(:cc)],
      c1.(:tell, [:cb, :boom]) ++ c2.(:tell_new, [:ca, :boom]),
      spawns: 15,
      invariants: [Laws.live_workers(0..3)],
      finally: [sup_in.([:running]), left.(3), in_order, all_run]
    ),
  rest_death_while_restarting:
    s.(
      3,
      [strategy: :rest_for_one, max_restarts: 5],
      [a, flaky.(:cb, 1), idle.(:cc)],
      c1.(:tell, [:cb, :boom]) ++ c2.(:tell, [:ca, :boom]),
      invariants: [Laws.live_workers(0..3)],
      finally: [sup_in.([:running]), left.(3), in_order, all_run]
    ),

  # 4
  any_normal:
    s.(
      4,
      [strategy: :one_for_one, auto_shutdown: :any_significant],
      [sig.(:ca, restart: :transient), idle.(:cb)],
      c1.(:finish_child, [:ca, :normal]),
      finally: [sup_in.([gave_up]), {SV.P, :started, [2]}, left.(0)],
      exits: [sup: :shutdown]
    ),
  any_temporary_crash:
    s.(
      4,
      [strategy: :one_for_one, auto_shutdown: :any_significant],
      [sig.(:ca, restart: :temporary), idle.(:cb)],
      c1.(:finish_child, [:ca, :boom]),
      finally: [sup_in.([gave_up]), {SV.P, :started, [2]}, left.(0)],
      exits: [sup: :shutdown]
    ),
  any_transient_crash:
    s.(
      4,
      [strategy: :one_for_one, auto_shutdown: :any_significant],
      [sig.(:ca, restart: :transient), idle.(:cb)],
      c1.(:finish_child, [:ca, :boom]),
      finally: [sup_in.([:running]), {SV.P, :started, [3]}, left.(2), all_run]
    ),
  any_insignificant:
    s.(
      4,
      [strategy: :one_for_one, auto_shutdown: :any_significant],
      [sig.(:ca, restart: :transient), kid.(:cb, :told, restart: :transient)],
      c1.(:finish_child, [:cb, :normal]),
      finally: [sup_in.([:running]), left.(1)]
    ),
  # terminate_child/2 is no end by itself
  any_terminated:
    s.(
      4,
      [strategy: :one_for_one, auto_shutdown: :any_significant],
      [sig.(:ca, restart: :transient), idle.(:cb)],
      c1.(:terminate, [:ca]),
      finally: [in_.([ok.(:ok)]), sup_in.([:running]), left.(1)]
    ),
  all_in_turn:
    s.(
      4,
      [strategy: :one_for_one, auto_shutdown: :all_significant],
      [sig.(:ca, restart: :transient), sig.(:cb, restart: :temporary), idle.(:cc)],
      c1.(:ends_in_turn, [:ca, :cb]),
      finally: [in_.([ok.({:alive_between, true})]), sup_in.([gave_up]), left.(0)],
      exits: [sup: :shutdown]
    ),
  # one ends while the start of the other one fails: that one comes back
  all_while_restarting:
    s.(
      4,
      [strategy: :one_for_one, auto_shutdown: :all_significant, max_restarts: 3],
      [
        sig.(:ca, restart: :transient),
        kid.(:cb, {:flaky, 1}, restart: :transient, significant: true)
      ],
      c1.(:both, [:ca, :cb, :normal, :boom]),
      finally: [sup_in.([:running]), left.(1)]
    ),
  # the same, but the other one waits behind a sibling whose start fails
  all_while_pending:
    s.(
      4,
      [strategy: :rest_for_one, auto_shutdown: :all_significant, max_restarts: 3],
      [sig.(:ca, restart: :transient), flaky.(:cb, 1), sig.(:cc, restart: :transient)],
      c1.(:both, [:ca, :cb, :normal, :boom]),
      finally: [sup_in.([:running]), left.(2)],
      exits: [sup: :shutdown]
    ),
  # a significant child ends normally as a sibling's crash restarts all
  any_vs_all_restart:
    s.(
      4,
      [strategy: :one_for_all, auto_shutdown: :any_significant],
      [sig.(:ca, restart: :transient), b],
      c1.(:both, [:ca, :cb, :normal, :boom]),
      finally: [sup_in.([:running, gave_up])],
      cover_finally: [ended: sup_in.([gave_up]), restarted: {SV.P, :started, [4]}],
      exits: [sup: :shutdown]
    ),

  # 5
  term_vs_crash:
    s.(5, [strategy: :one_for_one], [a], c1.(:terminate, [:ca]) ++ c2.(:tell, [:ca, :boom]),
      invariants: [Laws.live_workers(0..1)],
      finally: [in_.([ok.(:ok)]), {SV.P, :terminated, [:ca]}, left.(0), table]
    ),
  # its restart fails, and is tried again
  term_vs_failing:
    s.(
      5,
      [strategy: :one_for_one, max_restarts: 3],
      [flaky.(:ca, 2)],
      c1.(:crash_then, [:ca, :terminate, :ca]),
      invariants: [Laws.live_workers(0..1)],
      finally: [in_.([ok.(:ok)]), {SV.P, :terminated, [:ca]}, left.(0), table]
    ),
  restart_vs_crash:
    s.(
      5,
      [strategy: :one_for_one, max_restarts: 3],
      [flaky.(:ca, 1)],
      c1.(:crash_then, [:ca, :restart, :ca]),
      invariants: [Laws.live_workers(0..1)],
      finally: [
        in_.([ok.({:error, :running}), ok.({:error, :restarting})]),
        sup_in.([:running]),
        left.(1),
        table
      ],
      cover_finally: [restarting: in_.([ok.({:error, :restarting})])]
    ),
  delete_vs_crash:
    s.(
      5,
      [strategy: :one_for_one, max_restarts: 3],
      [flaky.(:ca, 1)],
      c1.(:crash_then, [:ca, :delete, :ca]),
      invariants: [Laws.live_workers(0..1)],
      finally: [
        in_.([ok.({:error, :running}), ok.({:error, :restarting})]),
        sup_in.([:running]),
        left.(1),
        table
      ],
      cover_finally: [restarting: in_.([ok.({:error, :restarting})])]
    ),
  start_vs_crash:
    s.(
      5,
      [strategy: :one_for_one, max_restarts: 3],
      [flaky.(:ca, 1)],
      c1.(:crash_then, [:ca, :start_same, :ca]),
      invariants: [Laws.live_workers(0..1)],
      finally: [
        in_.([ok.({:error, :already_started}), ok.({:error, :already_present})]),
        sup_in.([:running]),
        left.(1),
        table
      ],
      cover_finally: [present: in_.([ok.({:error, :already_present})])]
    ),
  # after terminate_child, one caller deletes and another one restarts
  delete_vs_restart:
    s.(
      5,
      [strategy: :one_for_one],
      [a],
      c1.(:terminate_then, [:ca, :delete, {:pid, :c2}]) ++ c2.(:on_go, [:ca, :restart]),
      invariants: [Laws.live_workers(0..1)],
      finally: [
        {SV.P, :pair_in,
         [[{ok.(:ok), ok.({:error, :not_found})}, {ok.({:error, :running}), ok.(:started)}]]},
        table
      ],
      cover_finally: [deleted: in_.([ok.(:ok)]), restarted: in2.([ok.(:started)])]
    ),
  restart_twice:
    s.(
      5,
      [strategy: :one_for_one],
      [a],
      c1.(:terminate_then, [:ca, :restart, {:pid, :c2}]) ++ c2.(:on_go, [:ca, :restart]),
      invariants: [Laws.live_workers(0..1)],
      finally: [
        {SV.P, :pair_in,
         [[{ok.(:started), ok.({:error, :running})}, {ok.({:error, :running}), ok.(:started)}]]},
        left.(1),
        table
      ]
    ),
  # a terminated child comes back with a sibling's crash (documented)
  term_sibling_crash:
    s.(5, [strategy: :one_for_all], [a, b], c1.(:terminate, [:cb]) ++ c2.(:tell, [:ca, :boom]),
      invariants: [Laws.live_workers(0..2)],
      finally: [in_.([ok.(:ok)]), in_order],
      cover_finally: [back: {SV.P, :runs, [:cb]}, down: {SV.P, :entry_is, [:cb, :undefined]}]
    ),
  # a crashed and its start fails; a is terminated. Nobody asked for b's end.
  term_strands_all:
    s.(
      5,
      [strategy: :one_for_all, max_restarts: 3],
      [flaky.(:ca, 1), idle.(:cb)],
      c1.(:crash_then, [:ca, :terminate, :ca]),
      finally: [in_.([ok.(:ok)]), sup_in.([:running]), {SV.P, :runs, [:cb]}]
    ),
  term_strands_rest:
    s.(
      5,
      [strategy: :rest_for_one, max_restarts: 3],
      [flaky.(:ca, 1), idle.(:cb)],
      c1.(:crash_then, [:ca, :terminate, :ca]),
      finally: [in_.([ok.(:ok)]), sup_in.([:running]), {SV.P, :runs, [:cb]}]
    ),
  # b waits for its restart behind a: deleting it is to be refused
  delete_pending:
    s.(
      5,
      [strategy: :one_for_all, max_restarts: 3],
      [flaky.(:ca, 1), idle.(:cb)],
      c1.(:crash_then, [:ca, :delete, :cb]),
      finally: [in_.([ok.({:error, :running}), ok.({:error, :restarting})]), left.(2)]
    ),
  restart_pending:
    s.(
      5,
      [strategy: :one_for_all, max_restarts: 3],
      [flaky.(:ca, 1), idle.(:cb)],
      c1.(:crash_then, [:ca, :restart, :cb]),
      finally: [in_.([ok.({:error, :running}), ok.({:error, :restarting})]), left.(2)]
    ),

  # 6
  look_restarting:
    s.(
      6,
      [strategy: :one_for_one, max_restarts: 3],
      [flaky.(:ca, 2), idle.(:cb)],
      c1.(:crash_and_look, [:ca]),
      finally: [
        in_.([
          ok.({[ca: :restarting, cb: :pid], 2, 1}),
          ok.({[ca: :restarting, cb: :pid], 2, 2}),
          ok.({[ca: :pid, cb: :pid], 2, 2})
        ]),
        left.(2),
        table
      ],
      cover_finally: [restarting: in_.([ok.({[ca: :restarting, cb: :pid], 2, 1})])]
    ),
  # b is about to be restarted, too
  look_pending:
    s.(
      6,
      [strategy: :one_for_all, max_restarts: 3],
      [flaky.(:ca, 1), idle.(:cb)],
      c1.(:crash_and_look, [:ca]),
      finally: [
        in_.([
          ok.({[ca: :restarting, cb: :restarting], 2, 0}),
          ok.({[ca: :restarting, cb: :restarting], 2, 2}),
          ok.({[ca: :pid, cb: :pid], 2, 2})
        ]),
        left.(2)
      ]
    ),
  # a child known to be gone
  look_noproc:
    s.(
      6,
      [strategy: :one_for_one],
      [kid.(:ca, {:exit, :normal}, restart: :temporary)],
      c1.(:look_noproc, [:ca]),
      finally: [in_.([ok.({[], 0, 0}), ok.(:monitored_in_time), ok.(:none)]), left.(0)],
      cover_finally: [noproc: in_.([ok.({[], 0, 0})])]
    ),

  # the temporal keys, on the smallest scenarios
  leads_to_restart:
    s.(1, [strategy: :one_for_one], [a], c1.(:tell, [:ca, :boom]),
      leads_to: [{{SV.P, :crashed}, {SV.P, :recovered}}]
    ),
  eventually_gives_up:
    s.(1, [strategy: :one_for_one, max_restarts: 1], [flaky.(:ca, 9)], c1.(:tell, [:ca, :boom]),
      eventually: [{SV.P, :sup_ended}],
      exits: [sup: :shutdown]
    )
}
