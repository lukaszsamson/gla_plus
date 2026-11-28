# Scenarios and properties

A scenario is a map (in an `.exs` file for `mix gla.check`, or passed to
`GlaPlus.Check.run/1`). Unknown keys and unknown bounds are errors.

## Processes

| Key | Meaning |
|---|---|
| `name` | Names the run directory `_gla/runs/NAME`. Letters, digits, `_`, `-`. |
| `files` | Elixir source files to compile for the scenario. |
| `modules`, `ebin` | Modules that are already compiled, and the directories to load them from (a dependency, unmodified). |
| `servers` | `[name: {Module, init_arg}]`: GenServers that exist from the start. |
| `statems` | `[name: {Module, init_arg}]`: gen_statem processes that exist from the start. |
| `clients` | `[name: {Module, :function, args}]`: processes that run one function. |
| `registered` | Names of the above that can also be reached as registered atoms. |
| `keep_alive` | Clients that stay alive after their function returns (a test process, the owner of a tree). |
| `expect_exit` | `[name: reason]`: a process that is meant to end with that reason. It is then no crash. |
| `replay` | what a replay of a counterexample on the BEAM is expected to end with: `[client: {:ok, value} \| {:exit, reason} \| :waiting, server: {:state, value}]`; used by `mix gla.check --replay` for its verdict |

`{:pid, name}` anywhere in an argument is that process's pid. Process
names are lower case, at least two characters, and not a word the
kernel's TLA+ uses.

Processes can also be started while the scenario runs (`spawn`,
`GenServer.start_link`, a supervisor's children). Each takes one of
`max_spawns` spare identities, named `spawned1`, `spawned2`, ... in the
order they are started.

## The environment

| Key | Meaning |
|---|---|
| `stubs` | `%{{Mod, :fun, arity} => {StubMod, :fun}}`: replaces a function by one written for the model. Private functions too. |
| `shared_ets` | `true`: ETS tables are used by processes other than their owner, and every use of a table that others can see is a step. Costs states. |
| `clock` | `false`: time is not modelled, a timer may fire at any moment. `:quiet`: there is a clock, and it moves only when no process can take a step (code takes no time). `true`: time may pass at any moment. |
| `timer_budgets` | `%{idle: n}` for the timeout a callback returns, `%{"file.ex:LINE" => n}` for timers started at a place: how often such a timer may fire. 0 holds it. |
| `floats` | `nil`: a float stops the check. `:fractions`: floats are exact fractions; see "What a result means". |

## Bounds

A run that exceeds a bound ends as `inconclusive`, never as a pass.

| Bound | Default | Meaning |
|---|---|---|
| `max_mailbox` | 4 | Messages waiting in one mailbox. |
| `min_int`, `max_int` | -8, 8 | The integers the program may compute. |
| `max_timer_fires` | 2 | How often timers without a budget of their own may fire in a run. |
| `max_call_timeouts` | 0 | How many calls with a finite timeout may time out. With 0 such calls wait. |
| `max_stack` | 16 | Return frames of one process. |
| `max_spawns` | 3 | Processes started during the run. |

## What is checked

| Key | Meaning |
|---|---|
| `props` | A TLA+ module that `EXTENDS GlaKernel` and defines the properties. |
| `invariants` | Names of state predicates in it that must hold in every state. |
| `properties` | Temporal formulas (refinement of an abstract specification). |
| `observe` | `true`: the module defines `TerminalObs`, and the result lists its value in every finished run (`terminals`). |
| `allow_crash` | Drops the generic `NoCrash`. |
| `skip_generic` | Drops generic checks by name. |
| `timeout`, `translate_timeout`, `workers` | Seconds for TLC, seconds for the translation, TLC worker threads. |

Checked without being asked: no process ends with an exit that is not
expected (`NoCrash`), no cycle of processes waiting for each other
(`NoWaitCycle`), no state in which processes are stuck without being
finished (reported as `Deadlock`), and that a finished run exists at
all.

## Writing a property

A property module sees the kernel's state through a few operators:

| Operator | Meaning |
|---|---|
| `State(p)` | The state a GenServer last returned; for a gen_statem the tuple `{State, Data}`. |
| `Done(c)` | The client's function has returned. |
| `Result(c)` | What it returned. |
| `Alive(p)`, `status[p].reason` | Whether the process lives, and its exit reason. |
| `Clients`, `Servers`, `Procs` | The sets of processes. |

Two things to know about what these hold:

- The exit reason of a process that an error ends is `{reason, []}`
  (the BEAM's `{reason, stacktrace}` with an empty stacktrace), of one a
  `throw` ends `{{:nocatch, value}, []}`, of one that called `exit/1`
  the reason itself. `expect_exit` takes the same terms.
- A property module extends the kernel, so every name the kernel
  defines is taken. A definition of your own with such a name is an
  error when TLC reads the module; pick another name.

Terms are records. To look inside:

| Elixir | TLA+ |
|---|---|
| `5` | `TInt(5)`, and `IntOf(x)` for the number |
| `:ok` | `TAtom("ok")`, and `AtomIs(x, "ok")` |
| `{a, b}` | `TTup(<<a, b>>)`, and `Elem(x, 1)` |
| `[a, b]` | `TList(<<a, b>>)`, and `x.l` for the sequence |
| `%{k => v}` | `MapGet(x, k)`, `HasKey(x, k)` |
| `"text"` | `TBin(<<116, 101, 120, 116>>)` |

A property that only needs the clients' results can use
`scenarios/results_props.tla`, whose `TerminalObs` is every client's
return value or exit reason; compare `result.terminals` in the test.
