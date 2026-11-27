# Step 29: DynamicSupervisor and Task

Roadmap milestone M7, third part. Like `supervisor.erl` in step 28,
neither was modelled: `DynamicSupervisor`, `Task`, `Task.Supervised` and
`Task.Supervisor` are translated from Elixir's own source. What the
model has of them is what Elixir 1.21-dev's code does.

## Scenarios, each with the BEAM's result

`DynamicSupervisor` (`test/step39_dynamic_supervisor_test.exs`, 11 cases):

| Scenario | Result |
|---|---|
| `start_link`, `start_child`, a call to the child, `count_children` | as on the BEAM |
| two children, `which_children` | two pids |
| a child whose `init/1` answers `:ignore`, one that answers `{:stop, :failed}` | `:ignore`, `{:error, :failed}`, no child kept |
| `max_children: 1`, a second child | `{:error, :max_children}` |
| `terminate_child`, twice | `:ok`, the child ends with `shutdown`; then `{:error, :not_found}` |
| a `:transient` child exits with `:crashed` | started again with another pid and its first state |
| a `:transient` child stops with `normal` | not started again |
| a crash with `max_restarts: 0` | the supervisor ends with `shutdown`, its linked starter sees it |
| `DynamicSupervisor.stop/1` | the child ends with `shutdown`, then the supervisor |
| a `DynamicSupervisor` as the child of a `Supervisor`, by name | as on the BEAM |

`Task` (`test/step40_task_test.exs`, 15 cases):

| Scenario | Result |
|---|---|
| `Task.async/1`, `async/3`, `await/1,2` | the value |
| two tasks awaited in the other order | each await takes its own reply |
| `Task.await_many/2` | the values in order |
| a task that exits, caller linked | the caller ends with the task's reason |
| ... caller traps exits | `await` exits with `{reason, {Task, :await, _}}` |
| `Task.start/1`, `start_link/1` | a process that runs the function |
| `Task.yield/2` | `{:ok, value}` |
| `Task.shutdown(task, :brutal_kill)` of a task that never answers | `nil`, the task is killed |
| `Task.Supervisor.async/2`, `async_nolink/2` (the task fails: a `DOWN` message), `start_child/2` | as on the BEAM |
| two tasks call one server | one result |
| two tasks that each read a counter and then write it back plus one | two outcomes: 2, and 1 (a lost update) |

## What it took

- **Aliases.** `Task.async` monitors the task with `alias: :demonitor`
  and the task replies to that reference. `monitor/3` with
  `alias: :demonitor` or `alias: :explicit_unalias`, `alias/0,1`,
  `unalias/1`, and `send` to a reference: the message goes to the
  process the reference is an alias of, while it is one (until
  `demonitor`, the `DOWN` message or `unalias`), and is dropped
  otherwise. `alias: :reply_demonitor` and `alias([:reply])` stop the
  check as unsupported.
- **`GenServer.stop/1,2,3`.** On the BEAM `proc_lib:stop/3` starts a
  helper process that sends the system message `{terminate, Reason}`.
  The model has it as Elixir code of its own (`GlaPlus.Prelude.stop/3`):
  the caller monitors the server and sends a request that the kernel
  takes in its turn, like any message of the mailbox; `terminate/2`
  runs; the caller gets `:ok` when the server ended with that reason and
  exits with the other reason when it did not. The timeout is not
  modelled. `Supervisor.stop` and `DynamicSupervisor.stop` come down to
  it.
- **`Process.info(pid, :registered_name)`** (and
  `process_info/2`). Other items are still unsupported.
- **`apply(:erlang, :apply, [fun, args])`**, how `Task` carries a
  closure.
- **`:logger.error/1,2,3`** and the other levels are skipped without
  looking at their arguments; `proc_lib:get_label/1` is `undefined`,
  `erlang:fun_info_mfa/1` a fixed value (it goes to `$initial_call`).

## Computed calls, again

A supervisor starts its children with `apply(M, F, Args)`, all three
held in values. Step 28 wrote out every exported function of the
scenario at each such call. With a second library module that does it
the generated module went to 39 MB and TLC ran out of memory reading it.
Four changes:

- **A candidate with effects is written once**, as process code of its
  own, and called through a return frame. The return is taken in the
  same step, so what can interleave is what it was. That also holds for
  a candidate that can reach itself through such a call (the `init/1` of
  `DynamicSupervisor` calls `init/1` of its callback module, which for
  `Task.Supervisor` calls `DynamicSupervisor.init/1`): written out at
  each call instead, the two were copied into each other without end.
- **Only functions that are named are candidates.** A function name in
  a value comes from somewhere: a candidate must have its name written
  next to a module in the scenario's code (`{Mod, :fun, args}` or
  `f(Mod, :fun, args)` with the module written out or in a variable,
  `{Mod, :fun}` with the module written out), or be an atom in the
  arguments the scenario gives its processes. A call that means anything
  else stops the check as unsupported when a run gets there; it does not
  pass silently.
- **Library callback modules are candidates in library code only.**
  `DynamicSupervisor`, `Task.Supervisor` and `Task.Supervised` take part
  when the scenario's code mentions the library module, and then a call
  of a value written in the library (a supervisor starting its child, a
  task running its function) can mean them. The same call written in the
  scenario's own modules means one of the scenario's modules: NimblePool
  mentions `Task.Supervisor`, and its `apply(worker, fun, args)` would
  otherwise have had every callback of `DynamicSupervisor` as a
  candidate (14 MB of generated module instead of 1). A scenario module
  that does call a library callback module through a value stops as
  unsupported.
- **Recursion through a value**, for code without effects.
  `Supervisor.child_spec/2` calls `child_spec/1` of a module, whose
  generated `child_spec/1` calls `Supervisor.child_spec/2`. Calls through
  a callback module and through `apply` count when the compiler asks
  whether such a function can reach itself. For code with effects they
  do not: the shared process code of the first point already handles it,
  and counting them made most of a callback module look like a loop.

## Costs and limits

- A generated module for these scenarios is 2 to 5 MB; a run takes 7 to
  20 s, nearly all of it translation and TLC reading the module. The
  state spaces are small.
- A scenario whose code mentions `Task.Supervisor` carries
  `DynamicSupervisor` too: a task's `apply(m, f, a)` can mean
  `DynamicSupervisor.start_link`, which is named in a child spec.
- `await` with a timeout: with `clock: :quiet` (which these scenarios
  need, like supervisor scenarios) the timeout of a `receive ... after`
  does not happen while something else can run.
- The crash report of a task is skipped; `$callers` and `$ancestors`
  are set as on the BEAM.
- Not tried: `Task.async_stream`, `Task.yield_many`, `Task.ignore`,
  `Task.Supervisor.async_stream`, `:rest_for_one`,
  `:supervisor`'s `simple_one_for_one`, `Supervisor.start_child/2`,
  `terminate_child/2`, `restart_child/2`.
