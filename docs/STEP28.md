# Step 28: supervisors

Roadmap milestone M7, second part. The plan was to model supervisors as
kernel data (children, strategy, restart budget). That was not needed:
with processes and GenServers started during the run (step 27), OTP's
`supervisor.erl` is an ordinary callback module, and it is translated
from OTP's own source like `sys.erl` before it. So is Elixir's
`Supervisor` (child specs, `Supervisor.Default`) on top.

No model of the supervisor was written. What the model has of it is what
OTP 28's code does.

## Scenarios, each with the BEAM's result

| Scenario | Result |
|---|---|
| `:supervisor.start_link(Mod, Arg)`, a call to the named child | the child is there when `start_link` returns |
| `Supervisor.start_link([{Worker, 5}], strategy: :one_for_one)` | the same, through `child_spec/1` and `Supervisor.Default` |
| the child exits with `:crashed` | the supervisor starts it again with its first state; a call made right after the `DOWN` message meets either no process (`noproc`) or the new one: two outcomes, both real |
| a crash with `intensity: 0` | the supervisor gives up: it ends with `shutdown`, its linked starter gets the `EXIT` message, the name of the child is free |
| `Process.exit(sup, :shutdown)` from the process that started it | `terminate/2` of the supervisor stops the child first (`shutdown`), then the supervisor ends |
| `which_children/1`, `count_children/1` | as on the BEAM |
| `:one_for_all`, two children, one crashes | the other is stopped with `shutdown` and both are started again |

`test/step38_supervisor_test.exs` (7 cases), 10 to 65 states each.

## What it took

- **OTP 28's `{timeout, Time, Message}`** in a callback's return (the
  supervisor uses it to hibernate when idle): an idle timeout that sends
  `Message`.
- **The exit signal of the parent.** A GenServer that traps exits ends
  when the process that started it with `start_link` sends it an exit
  signal: `terminate/2` runs with that reason, and `handle_info/2` does
  not see the message. Only for servers started during the run; the
  scenario's own servers still have no parent.
- **Effects behind a computed call.** `apply(M, F, Args)` with the
  module in a variable (the child's start function) now counts as having
  an effect when one of the functions it can mean has one, so the code
  around it becomes process code.
- **`maps`**: `fold/3` and `foreach/2` with a closure that has effects
  run over the list of pairs; `iterator/1`, `next/1`; whatever else is
  not a BIF comes from `maps.erl` (`update_with/3`).
- **`logger:allow/2`** (what Erlang's `?LOG_` macros ask first) answers
  no, like Elixir's Logger macros.

## A scenario with a supervisor

    clock: :quiet,                  # restarts read the time
    timer_budgets: %{idle: 0},      # the hibernate timer is held
    bounds: %{max_int: 5000, max_spawns: 5},
    expect_exit: [spawned2: :crashed]

The supervisor reads `monotonic_time` when it counts restarts, so the
scenario needs the clock; its hibernate timer (1000 ms idle) is held at
zero fires, which is an assumption the result lists; `max_int` has to
hold the child's shutdown time (5000). Every restart takes a new spare
process: `max_spawns` bounds the number of restarts in a run.

## Costs and limits

- The generated module for a supervisor scenario is about 6.5 MB and a
  run takes about 25 s, which is translation and TLC reading the module;
  the state spaces themselves are small. (I did not measure how the 25 s
  split between the two.)
- Crash reports and progress reports are skipped.
- Not tried yet: `rest_for_one`, `simple_one_for_one`,
  `start_child/2`, `terminate_child/2`, `restart_child/2`,
  `DynamicSupervisor`, `Task.Supervisor`, a supervisor under a
  supervisor, `Supervisor.stop/1` (it goes through `proc_lib:stop`).
- The restart limit counts restarts within a period of real time; with
  `clock: :quiet` code takes no time, so every restart of a run falls in
  one period.
