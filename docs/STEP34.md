# Step 34: review round 7, towards a public alpha

Two reviews of steps 30 to 33 and of the state of the library. Every
claim about behaviour was first run on the BEAM and in the model
(`test/fixtures/review7.ex`): all eight probes disagreed with the BEAM.

## Findings

| Finding (who) | Before | Now |
|---|---|---|
| `Registry.update_value/3` on a `:duplicate` registry (GPT) | `{2, 1}`, a pass | `ArgumentError`, as on the BEAM |
| A float that tells a fraction from a double: `0.1 + 0.2 != 0.3` exits on the BEAM (GPT) | `:ok`, a pass | floats are an option (`floats: :fractions`); without it a float stops the check, with it the result line says what arithmetic it holds for |
| Replay printed `REPRODUCED` for a pass with an empty trace (GPT) | a verdict | a verdict needs a counterexample with a trace; a turn of a process that does not exist is `COULD NOT REPLAY` |
| Enumeration of a struct went to `Enumerable.Map` (Gemini) | the struct's fields as pairs, a pass | unsupported (the BEAM raises `Protocol.UndefinedError`) |
| A via name of a registry that is not started, or is `:duplicate` (Gemini) | `nil`, or an exit with `noproc` | `ArgumentError`, in `whereis`, `call` and `cast` |
| `GenServer.stop` of a pg scope or a registry (Gemini) | deadlock | it answers and ends, as the gen_server it stands for |
| Two processes starting the same registry or scope (Gemini) | the second raised `ArgumentError` | `{:error, {:already_started, pid}}` |
| A timer for a name that is registered before the timer is due, with the clock (Gemini) | dropped at once; `:lost` was an outcome | it waits for its time |
| Replay: servers' `init/1` untraced, registered names ignored, the helper of `proc_lib:stop/3` numbered, exits of servers not reported (Gemini) | names shifted, silence | servers start under tracing, names are registered, the helper is left alone, exits of every process are printed and can be expected |
| Replay: absolute paths, clients that exit although the scenario keeps them alive (GPT) | | relative paths, kept clients stay |
| `tlc_ms` left out the run that collects outcomes; `java -version` on every run (GPT, Gemini) | | every run of TLC is timed and named; Java and the jar's hash are looked up once per VM |
| The jar was not checked against its pinned digest (both) | recorded afterwards | installed only when the SHA-256 is the pinned one |
| A misspelt bound was ignored (Gemini) | the default | an error |

Not changed:

- **Terminal observations may come before a pg scope has removed a dead
  member** (Gemini). That is what the step of its own is for: both
  answers are outcomes, as on the BEAM.
- **Between a registry's name and its tables another process sees a
  registry that raises** (Gemini): Elixir's own registry has that window
  while its supervisor starts.

## One run of TLC for a pass

A pass counts only when some run finishes, which a second run of TLC
used to establish. The run that checks the properties now says when it
has seen a successful terminal state (`GlaSuccessProbe`); only when it
has not is the second run made. A small passing check: 1.6 s to 0.8 s.

Not done: running the test modules in parallel. `Loader.compile_file/1`
changes compiler options of the VM, the tracker tests replace loaded
modules, and two checks with one name share a directory (GPT); that
wants separate VMs and directories first.

Measured on the whole default suite, alone on the machine: 33 minutes
before, 18 minutes after (617 cases).

## The primitives, in bulk

Three review rounds in a row found their bugs below the libraries: in
links, monitors, aliases, timers. `test/step55_primitives_test.exs` is
48 small programs, each run on the BEAM and in the model: links and exit
signals, monitors, aliases, timers, names, exceptions, ETS between
processes, the Registry model. The first run had 14 of the first 34
differ. Most were the harness; four were the model:

- **A message sent through an alias.** On the BEAM
  `send(alias, m); Process.unalias(alias)` loses `m`, also when a process
  sends to itself: the message is the receiver's only once the receiver
  has handled it as a signal, which it does at a receive, and the alias
  is looked at then. The model delivered at send time. Now a message
  that came through an alias is taken back if the alias ends before the
  receiver gets to a receive, or kept if the receive comes first: both
  are outcomes, as both happen on the BEAM (a process that is scheduled
  out in between keeps the message). Not when the alias ends by the
  sender's own `DOWN`: signals of one process arrive in order.
- **The exit reason of an error.** A process that a `raise` ends has
  the reason `{exception, stacktrace}`, one that a `throw` ends
  `{{:nocatch, value}, stacktrace}`. The model had the bare reason, and
  a program that matches the tuple waited for ever: a deadlock that the
  BEAM does not have. The model's stacktrace is the empty list.
  **This changes what properties and `expect_exit` see**: `:badarg`
  became `{:badarg, []}` (one property file of the repository compared
  with the bare atom and had to follow).
- `Process.demonitor(ref, [:info])` and `read_timer/1` were missing.

The 14 programs for ETS and the Registry model all agreed.

A lesson about names: a new operator of the kernel, `Seen`, had the
name of a definition in a property file, and that scenario stopped
parsing. Property modules extend the kernel, so its names are theirs
too; the operator is `AliasSeen` now, and the guide says so.

## A protocol that did not drive the implementation

Finch's HTTP/1 pool (finch 0.21.0, `Finch.HTTP1.Pool` over NimblePool),
unmodified, chosen because nothing in the model was built for it
(`test/step56_finch_pool_test.exs`). It keeps itself in a `Registry`,
its metrics in `atomics` behind a `persistent_term`, starts its
connections lazily, and its tests here ask the pool for its state with
`sys:get_state/1`. Replaced: the connection (Mint underneath),
telemetry, the clock.

It ran on the second attempt; the first lacked one module in the
scenario's list. What it needed that earlier steps had built for other
reasons: the Registry model, atomics, persistent_term, improper lists
(for `sys:get_state`), `put_in`/`update_in`.

| Scenario | BEAM | Model |
|---|---|---|
| one request | `{:ok, [{:status, 200}, :get]}` | the same; 182 states |
| a request, then the pool's metrics | 0 in use, 1 available | the same |
| two clients, one connection | both served | the same; 2,752 states |
| a client is killed while it has the connection, the next asks | served; 0 in use, 1 available | the same and nothing else; 748 states |

The last is the property: a death must not cost the pool its connection
or leave its count wrong. A mutant of the pool without the line that
corrects the count in `handle_cancelled/2` is caught: the request is
still served, and one connection counts as in use for ever.

Without `clock: :quiet` the first result was a counterexample, and a
true one for a model without time: the checkout's 5 s timeout fires and
Finch raises "unable to provide a connection".

The tests take finch and nimble_pool from a local build
(`GLA_FINCH_EBIN`, `GLA_NIMBLE_POOL_EBIN`); they are not fetched, and
the cases do nothing where there is none.

## Towards publishing

- `mix gla.check` takes `--replay` (writes `replay.exs` next to a
  counterexample), `--timeout`, `--workers`, and exits with 1 for a
  counterexample and 2 for unsupported or inconclusive.
- `examples/counter`: the lost update and its repair, self-contained,
  and a test that runs it as the guide does.
- Guides: getting started; scenarios and properties (every option,
  every bound, the vocabulary of a property); what a result means
  (assumptions, the float option, the models of libraries, and the
  table of what has actually been run).
- README: one list of what is translated and what is not, instead of
  "since step N" additions that contradicted each other.
- `mix.exs`: description, package files, docs.

Left to the owner of the project: **the licence** (and with it
`licenses:` and `links:`, without which `mix hex.build` refuses), and
which Elixir and OTP versions to promise. It is developed and tested on
Elixir 1.21-dev and OTP 28 only.

## Census

With floats counted as not translated (they are an option with another
arithmetic): 94% of entry points, 109 of 129 whole modules (84%). With
the option: 96% and 114.

## The older db_connection scenarios on the real tree

Step 23 has its pool scenarios with a stub for the pool's supervisor:
one process of the scenario stood for the connection. Four of them now
also run with nothing of the tree replaced
(`test/step43_db_tree_test.exs`):

| Scenario | With the stub (step 23) | On the tree |
|---|---|---|
| two clients, one connection | both hold it in turn | the same; 12,444 states, 36 s |
| a client disconnects, the next asks | the connection is made again | the same; 17,568 states, 45 s |
| #357: a checkout whose deadline has passed | refused | the same; 18,228 states, 47 s |
| ... on the code before the fix | `NoGrantAfterDeadline` | the same counterexample; 7,958 states |

The scenarios with the stub stay: they are the small ones (hundreds of
states), and the ones with time passing at any moment are too large
with seven more processes.

## Task.async_stream

`GlaPlus.Models.TaskStream` (`test/step57_async_stream_test.exs`, 11
cases against the BEAM). Elixir's own goes through a process between
the caller and the tasks and a stream of functions with effects. In the
model the process that enumerates the stream starts the tasks itself, at
most `max_concurrency` at a time, and takes their results; a function of
`Enum` given such a stream runs as process code.

Checked against the BEAM first, and modelled accordingly: a caller that
traps exits gets `{:exit, reason}` for a task that failed and no `EXIT`
message; one that does not ends with the task's reason. Two tasks that
each read a counter and write it back plus one: 2, or 1 (a lost update).

Not modelled: the timeout (a task that never answers is waited for),
`on_timeout`, `zip_input_on_exit`, a suspended stream (zip). Without
`max_concurrency` the scenario has to stub `System.schedulers_online/0`,
which is the default and differs from machine to machine.

## Licence

Apache License 2.0. `mix hex.build` builds the package; `links:` is
empty until the repository has an address.
