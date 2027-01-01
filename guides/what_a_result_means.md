# What a result means

A check ends in one of six ways (`kind`: `:counterexample`, `:pass`,
`:unsupported`, `:inconclusive`, `:no_violation_found`,
`:not_covered`). Only one of them is a statement about your program
without a condition attached.

| Result | Means | Exit status of `mix gla.check` |
|---|---|---|
| `COUNTEREXAMPLE property` | A schedule that violates the property, as a trace. | 1 |
| `PASS (exhaustive ...)` | Every schedule of this scenario, within its bounds and under the assumptions listed, satisfies the properties, and at least one run finishes. | 0 |
| `PASS (not exhaustive: ...)` | The same for the schedules that were explored; the line says what cut the exploration (a timer budget, a call-timeout budget, table uses that ran as one step, `ets_select: :continuation`). | 0 |
| `UNSUPPORTED text` | A run reached code or a library feature the model does not have. Nothing is said about the program. | 2 |
| `INCONCLUSIVE text` | A bound was exceeded, TLC or the translation ran out of time or memory, or no run finishes (a pass would have been vacuous). | 2 |
| `NO VIOLATION FOUND in N random runs of depth ≤ D (seed S): not a pass` | A random search (`search: {:random, ...}`, `--random`) made its N runs and none of them violated a property. Nothing is said about the runs it did not make: it is not a pass, and `GlaPlus.Laws.check!/2` does not take it (with `exhaustive: false` neither). A counterexample found by a random search is reported as `COUNTEREXAMPLE`, says so, and is as real as any other; with no run that reaches a successful end it is `INCONCLUSIVE` (vacuous). | 2 |
| `NOT COVERED text: not a pass` | It would have been a pass, but an entry of `cover:` or `cover_finally:` (what the runs must reach) was reached by no run: the properties hold, and not in the situation the scenario is about. Or a law never had anything to check: `Laws.membership_consistent/4` no watcher and membership to compare, `Laws.bounded_concurrency/2` no active operation, `Laws.waiters_released/2` no waiter. Then `text` begins with `vacuous:` and says what was missing. `text` names the entries; `(not exhaustive)` and "within the bounds" say that a bound cut the search. Not a pass, and `GlaPlus.Laws.check!/2` does not take it. With a counterexample, or any other result, the entries are listed as far as they are known (`result.cover`) and do not change it. | 2 |

`result.exhaustive` is `true` only when a whole search ran with nothing
cut: for such a pass, and for a `NOT COVERED` that came from one. It is
`false` for a counterexample and for the other results.

`mix gla.check --exhaustive` counts a pass that is not exhaustive as
inconclusive. The status is 3 when the check could not be run at all
(wrong options, a project that does not compile, no such scenario
file). All switches are in [Commands and environment](commands.md).

A counterexample can include observations from a separate search for
finished runs. Check `result.limits` or the `limits` field in
`manifest.json` before using that list. A timer or call budget can
leave out other outcomes. A completed search for observations does
not make the original search exhaustive.

Use `mix gla.check scenario.exs --explain` for suggestions when a check
stops early or leaves work unexplored. For example, when a timer is
pending with `max_timer_fires: 0`, the command suggests trying
`max_timer_fires: 1` in `bounds`. That allows one more firing per run.
A repeating timer can still outlast the new budget. Increasing
`--timeout` gives TLC more wall time and leaves timer budgets unchanged.

The suggestions cover common bounds, random searches, missing coverage
and vacuous results. They use the existing report. The command does
not edit the scenario, rerun TLC or change the exit status.

When comparing two checks, use `workers: 1` (the default). TLC stops at
the first violation it reports. With several workers, the same search
can report a crash on one run and a mailbox bound on another. Keep the
counterexample. Raise the bound and run again to explore further.

How many random runs to ask for. Measured on three known violations of
traces of 300 to 900 steps (docs/STEP41.md, steps 112 and 114): ask
for a depth of at least the length of the trace you are looking for
(1.5 times was enough). With one TLC on the machine each was found in
the first or second run, in 10 to 25 s of TLC, most of it TLC's start (which has since
become 4 to 6 s shorter),
and a run of a thousand steps took a second or two; with many TLC
processes at once on the same machine the same searches took minutes
(step 112), so give a random search the machine. A run ends where
nothing but the stutter is left, so a depth larger than needed costs
little. More workers did not find these sooner, and with more than
one the seed no longer gives the same runs.
A search that is stopped by its time limit found nothing and says so
as inconclusive; one that ends with `NO VIOLATION FOUND` is no
evidence of absence, and for a violation that needs one schedule in
many it has not been shown to find it.

## Timing and comparing checks

Run `mix gla.bench examples/counter/repaired.exs --repeat 3` for wall,
translation and TLC times in milliseconds. Each row gives the verdict
and the state count: distinct states for an exhaustive check or states
checked in a random simulation. Only wall time covers the whole check,
including any retry with node steps apart.

Use `mix gla.profile examples/counter/lost_update.exs` to see where
one check spends its time. The first run of TLC finds the violation.
A second run with `outcomes.cfg` collects the terminal observations.
Each JVM launch, parsing, semantic analysis, initialization and search
appears separately when TLC reports those milestones. Timings are
estimates from when output arrives. Buffered lines can make an interval
look very short, and missing lines leave time in the preceding interval.
The total includes loading the scenario, retries and processing the
result, but excludes compiling the Mix project. The command uses no
pass cache and exits like `mix gla.check` without options.

To measure several checks together, use a fresh path for each run.

```sh
GLA_PHASES="$PWD/phases.tsv" mix gla.check examples/counter/repaired.exs
mix gla.profile --suite phases.tsv
```

The second command reads the file without running TLC. It sums seconds
by test partition and configuration. Parallel searches overlap, so their
sum can exceed elapsed time. Each call that reuses a JVM counts as
`shared`. A `fallback` includes the shared attempt and the new JVM.
The file is append-only. Passing several files adds their totals.

`mix gla.compare examples/counter/lost_update.exs examples/counter/repaired.exs`
checks both scenarios and shows fields that differ, including coverage
and state counts. For a trace it reports the first differing step. For
terminal observations it compares the sorted lists and shows the first
difference. These positions count from 1.

The command exits with 0 for agreement, 1 for differences, 2 for an
unsupported or inconclusive result and 3 when the task cannot run the
comparison, for example because a scenario file is missing. Two
counterexamples can agree. Neither command uses the result cache.

### Sharing one model between searches

With `GLA_SHARE_TLC=1`, a check can reuse the JVM and the analyzed model
when collecting terminal observations after a failure or finding a
witness for `:one_outcome`. These follow-up searches require a model
without coverage probes.

`GlaPlus.Check.run_many([first, second])` returns the results in order.
With the same option it can also share initialization across up to eight
distinctly named scenarios at a time. They must use the same sources
and generate the same program and TLC configuration except for the
initial process arguments. An incompatible scenario ends the current
group. Later consecutive scenarios can still share. A terminal or witness
search can use the current input's JVM. Before moving to the next input,
TLC restores the original invariants and clears the witness. Each search starts
with fresh coverage probes, queue, fingerprint set, trace and timeout.
The original model files remain runnable in each scenario's directory.
The JVM closes at the end of the group. A timeout ends the session
immediately, including when it happens during a follow-up search.
Later inputs can still run in separate JVMs.

Sharing is experimental and off by default, including in GLA+'s test
tiers. It requires a single worker, exhaustive search on Unix, the
pinned TLC 1.7.4 and `javac` next to `java`. Custom TLA+, liveness and
`GLA_FAST_FP=1` use separate launches. Incompatible groups, including
those with node restarts or `node_steps: :together`, run independently.
The helper compiles once per BEAM VM.

### Reusing fingerprints in a long search

Try `GLA_FAST_FP=1 mix gla.coverage SCENARIO.exs --workers 4` or set the
same variable for `mix gla.check`. This experimental option is off by
default. It needs the pinned TLC 1.7.4 jar and `javac` next to the selected
`java`. Compiling the helper on first use in a BEAM VM can cost more than
it saves on short checks.

TLC fingerprints a tuple of state components for each successor. Each
worker remembers the previous calculation for each position. It can reuse
the result when both the component object and the fingerprint entering
that position are unchanged. This helps most when many successors share
large values near the start of the tuple. The search still explores the
same transitions. Random simulation and checks that keep the last action
for liveness skip this optimization.

## Which branches did the model reach?

Run `mix gla.coverage examples/counter/lost_update.exs` to see which
alternatives the scenario exercises. The counter receives reads and
writes, but the clients never ask it to increment in one call.

```text
hit  examples/counter/counter.ex:7  Example.Counter.handle_call/3  clause #1 (:read)
hit  examples/counter/counter.ex:8  Example.Counter.handle_call/3  clause #2
unseen  examples/counter/counter.ex:9  Example.Counter.handle_call/3  clause #3 (:inc)
2 of 3 translated alternatives observed within bounds.
```

The repaired client only asks for `:inc`. To see all three clauses reached
across the two scenarios, run

```sh
mix gla.coverage examples/counter/lost_update.exs examples/counter/repaired.exs
```

Each alternative counts once. A hit in either search suffices. Both
scenarios must use the same BEAM for a shared module, so that a hit in
one build cannot hide a missing branch in another. If any search is
incomplete, hits still count and the remaining alternatives say
`unknown`. For a condition that every check must reach, put a predicate
in `cover:`.

The report lists translated function clauses, branches (including
`case` and `if`), receive clauses and their timeout arms from `files:` and
`modules:`. A hit means a step took that body. A rejected guard or a
message skipped in the mailbox does not count. Two paths can both
count even when they lead to the same state.

Positions and numbering come from Core Erlang. A compiler can reorder
alternatives, combine them or remove them altogether. A clause with no
source position or a function that was never translated can be absent.
The numbers describe those translated alternatives only. They can vary
between Elixir and OTP versions.

The search uses the scenario's `workers:` setting (default 1). For a larger
search try `mix gla.coverage SCENARIO.exs --workers 4`. A branch counts
once across all workers. With a time limit, which branches the workers
reach before the search stops can vary.

This is a separate exploration with node steps apart and the scenario's
bounds. It requires `search: :exhaustive`. It skips the
properties, observations and deadlock checks so it can keep looking
after a violation. Run `mix gla.check` for the verdict.

- Status 0 means all searches completed. `unseen` applies only to the
  supplied scenarios and their bounds.
- Status 2 means incomplete coverage, for example after a timeout or
  an unsupported operation. Alternatives without a hit say `unknown`.
- Status 3 means the command could not run, for example if compilation
  fails or evaluating the scenario raises, throws or exits.

## Sampling real client returns and exits

`mix gla.diff examples/counter/lost_update.exs --trials 10` asks whether
the model includes the results the clients returned together on the BEAM.
It replaces the scenario's properties, checks, coverage and observation
with a collection of the client returns. Generic safety checks still run.
For instance, this counter's clients both return `:ok` even when they lose
an increment. The sample can agree while `mix gla.check` finds the lost
update. By default server state, mailboxes and the order of operations
are outside the comparison.

Run trusted code only. The scenario and its files are loaded in a fresh
VM. Each trial uses the same compiled files. On one node it starts
another unnamed VM. This isolates process names and tables. Files and other external
resources remain shared. The command starts clients waiting, then starts
GenServers followed by state machines in list order before releasing the
clients. The first client released rotates on each trial. A server can
take a client or earlier server pid as input. Applications from the
project are on the code path and are not started automatically.

Two setup differences make a comparison incomplete before trials start.

- The model registers all names before the first `init/1`. The real trial
  registers each server as it starts. Only clients and the first server
  or state machine in startup order can appear in `registered:`.
- A nonempty `timer_budgets:` can exclude a firing that the BEAM allows.
  The trial has no way to enforce those limits.

The default comparison requires normal client returns. For a scenario with
`expect_exit: [alice: :shutdown]`, add `--exits` to compare each client's
`{:ok, value}` or `{:exit, reason}`. A client returning `{:exit, :normal}`
and one calling `exit(:normal)` then give different results. This mode
requires clients to terminate and refuses `keep_alive`. An exit reason
shaped like `{reason, list}` makes the comparison incomplete because the
model replaces an exception's stacktrace with `[]`.

Use `--mailboxes` to compare each client's normal return together with
its ordered mailbox after all clients have returned. Include every
client in `keep_alive`. For example, a cast leaves `{:"$gen_cast", request}`,
distinct from a plain message `{:cast, request}`. The command waits for
all returns before each client sends a private marker to every client.
Per-sender ordering puts any earlier messages before that marker. Each
client removes the markers and reports the remaining messages in order.

Only use this mode if all messages come from the clients themselves.
The command refuses servers and state machines, expected exits, and model
runs that start workers, schedule message timers or lose a client.
Use plain data for messages too. A client death before the snapshot
makes the trial incomplete. Use `--exits` separately to study terminating clients.

Use `--resources` to compare each normal return together with the
client's links, the number of outgoing process monitors per target
and the number of ETS tables it owns. The command waits for the same
markers as `--mailboxes` before inspecting the parked clients. Both
modes require all clients in `keep_alive`, without servers, workers
or message timers. Monitor targets must be client pids. A registered
name can change owners, so monitoring by name stops this comparison.
It counts tables without comparing their contents or identity.
A resource that disappeared before the snapshot is outside this check.

Use an exhaustive search and no stubs, replacement `ebin` paths
or disabled safety checks. Return plain data.
The command cannot compare pids, references, ports or functions.
By default each trial gets five seconds after boot and link setup.
Change that with `--timeout SECONDS`. Each peer has 30 seconds to boot
and 15 seconds to start Elixir. A timeout in either phase makes the
comparison incomplete. Loading the scenario and compiling its files
gets 30 seconds. The model uses the scenario's limits, with
an overall deadline allowing for translation, two searches and 30 seconds
of overhead.

- **0** means that every sampled outcome was among the model results.
  The command counts model results that did not occur in the sample.
  The sample cannot establish that they are impossible.
- **1** shows the first BEAM outcome missing from the model. Check the
  model's bounds and assumptions before concluding that it is a bug.
- **2** means the comparison was incomplete. A model without exhaustive
  results, an unexpected client crash or a trial timeout can cause this.
- **3** means the command could not run, for example a missing file.

### Sampling on two or three nodes

`mix gla.diff examples/accounting/batch.exs --trials 3` compares the joint
returns of the requester and responder. As on one node, the command
replaces the laws of the scenario. A message left in the requester's
mailbox has no effect on a comparison of its return value.

With `nodes:`, each trial starts fresh loopback peers. It checks the
initial links before releasing any client. `links:`, `auto_connect:` and
`connect_all:` have the same meanings as in the scenario. Each peer can
run several clients. The first peer released rotates between trials.
Peers report over standard I/O even after a disconnect. One timeout
covers the whole trial after link setup.

Pass a client as `{:pid, :bob}` and obtain its node with `node(bob)`.
A literal `:right` in the program remains that atom on the BEAM.
Actual node names in the results are mapped back to the scenario's
names. Avoid comparing the spelling or order of node names, since
the real names change with each trial.

To compare a monitor history, return the notifications in receive
order. For example, a subscriber that knows the member pid can record
each change with a helper like this one.

```elixir
defp event(ref, member) do
  receive do
    {^ref, action, :red, [^member]} -> {action, node(member)}
  end
end
```

If the subscriber returns `[event(ref, bob), event(ref, bob)]`, a
join followed by a leave differs from two joins. A missing notification
that leaves the subscriber blocked makes the trial incomplete. No
ordering between the observations of different clients is inferred.

Use only `clients:` as the initial processes, with the default return
comparison or `--exits`. Clients can start other processes themselves.
Node stops and starts are outside this mode. A call to
`GlaPlus.Node.stop/1` or `start/1` can leave a trial waiting until its
timeout. The command refuses `restart:`, `servers:`, `statems:`,
`--mailboxes` and `--resources` on multiple nodes.

### Checking arguments and option lists

Run `mix gla.diff --arguments list` for the argument checks. For example,
`mix gla.diff --arguments :erlang.element` starts with a valid tuple
lookup and varies one argument at a time, including out-of-range positions
and non-tuples. Use `--case 2` to repeat just the zero-index call or
`mix gla.diff --arguments all` for the entire sweep. In the printed
arguments, `:self` and `:ref` stand for the caller and a fresh reference.

For example, `mix gla.diff --arguments :ets.update_counter --case 14`
checks that a mixed list of tuples and integers raises `:badarg` and
leaves the key absent. The probe compares both the result and the row
after the call. Storage probes create a fresh table, counter or atomic array for
each case.

Run `mix gla.diff --options list` for the supported entry points.
For example, `mix gla.diff --options :counters.new` tries defaults,
valid options, invalid elements and duplicate options in both orders.
`mix gla.diff --options :counters.new --case 4` isolates the duplicate
`[:atomics, :atomics]`. The entire sweep is `mix gla.diff --options all`.

The four-argument forms have their own targets. For example,
`mix gla.diff --options :gen_server.start/4` checks the explicit
registered name and link, and `mix gla.diff --options Process.spawn/4`
checks the child's link and the tag of the monitor notification.

These generated calls use literal options. Each case returns a small
observation, such as a table's type, protection and key position, or
the caught error kind and reason. A timer start checks acceptance of
the options, without waiting for delivery. These are deterministic
observations. The model must give exactly the value returned by one
fresh BEAM per case. A missing or extra outcome gives status 1.

A single search can cover multiple cases. It chooses the case first and
includes its number in the result. If the search stops, the command splits
the batch until it isolates the problem. An unsupported case or incomplete
search gives status 2 when no other case differs. It contributes no match.
If the isolated model probe deadlocks or crashes and the BEAM probe
returns, that is a difference. An ordinary scenario can have both a
failing schedule and a successful one, so this rule only applies to
deterministic probes. A command error stops the sweep with status 3,
or status 1 if it already reported a difference.
Use `--timeout` for the BEAM trial limit.
Both sweeps are separate from the test tiers.

## Reusing an exhaustive pass

`mix gla.check scenario.exs --cache` still loads and translates the scenario.
For an identical check it can skip TLC and read the earlier output into
the new run directory. The report says `cache hit`. The library option is
`GlaPlus.Check.run(scenario, cache: true)`. Omit the option for a fresh run,
as the test and release commands do.

The in-memory compiler cache is separate. List files in compilation
order in `files:`, with macro providers before callers. Changing an
earlier file recompiles the later ones even when their own text is
unchanged. The loader keeps one source revision per path. A file that
declares `@external_resource` and every file after it are recompiled on
each check, even when the resource is missing. Declare any files your
code reads at compile time.

Only exhaustive passes requiring a single TLC run are stored. The key
includes the scenario, bounds, inputs, translated modules, generated files,
kernel, TLC jar and runtime versions. Use this only in a trusted working
directory with deterministic properties. A custom TLA+ module reading
external state can change its answer without a change of file.
The cache uses up to 64 slots of 4 MiB each under `_gla/passes`.
A larger output is skipped. Removing that directory clears the cache.

## Looking for a shorter random counterexample

With `--shorter`, a random counterexample of two or more steps gets up
to three further TLC simulations with one worker and new seeds. They
share at most 15 seconds of TLC time, or the scenario timeout if lower.
They use a copy of the same generated model, properties and bounds. Only
the simulation depth and seed change when the original used one worker.

The first strictly shorter violation of the same TLC invariant or
deadlock is printed separately. It may show a different bug. The original
remains the input to diagnosis and replay, and the original exit status
stands. Finding no alternative tells us nothing about minimality.

For example, try the job lost during shutdown from the repository root.

```sh
mix gla.check examples/shutdown/lost_job.exs --random 100 --depth 100 --seed 1 --workers 1 --shorter
```

If the alternative reports seed 2 and depth 22, run it directly with
the same run count and a single worker.

```sh
mix gla.check examples/shutdown/lost_job.exs --random 100 --depth 22 --seed 2 --workers 1
```

Use the values printed by your run. Keep the scenario, toolchain and
sources unchanged. Copy any output you want to keep before rerunning
the same scenario, as a new run may remove the old run directory.

## A counterexample

The trace is a sequence of steps of the model. Each step is one process
running until its next effect: a send, a call, a receive, a process
start. A counterexample is a witness in the model. It is a witness on
the BEAM when the model's assumptions hold for the run.

What ends a step is what others can see or change: sends, calls,
receives, monitors, links, starts, names, `:persistent_term`,
`GlaPlus.Model.choose/1`, and with `shared_ets` the uses of tables.
Reading what others can change is such a step too: a lookup of a name
(`Process.whereis/1`, `GenServer.whereis/1`), `Process.info(self(),
:links)`, `Process.alive?/1`. So two lookups are two steps, and a name
can change hands between them. Claiming the name of a named ETS table,
finding it taken and deleting the table are steps also without
`shared_ets`. Time passes only between steps: code that needs two clock
readings in one step to differ is not explored.

A call from outside a module finds its exported functions only, as on
the BEAM: a private function reached by `Mod.f/1`, `apply/3`,
`&Mod.f/1` or `spawn/3` gives `:undef`, and a private callback is no
callback.

`mix gla.check --replay` writes a script that runs the same processes
on the BEAM in the order of the trace. One-node replay requires a
scenario without stubs. Distributed replay can use [clock and timer
stubs](stubs.md), and its verdict then depends on those replacements. With
`nodes:` the script starts real nodes, follows the trace step by step,
and is not written for a trace that it could not follow. Its last line
says how much the run has shown: `REPRODUCED` where the property itself
was asked of the nodes, `OUTCOME MATCHED` where only the steps and the
end were compared (the guide [Distributed scenarios](distributed_scenarios.md) has the table).

On one node, replay is coarser than the model: a turn lasts until the process waits,
and timers fire by the real clock. When the script cannot follow the
trace it says `COULD NOT REPLAY`.

A counterexample found with `async_signals: :all` is replayed like one with
`nodes:`: on one started node, each step compared, and with the property asked. In such a
trace a message arrives later than it was sent, and on a real
node it is with its receiver at once. The script gets the order in one of two
ways, and says for which steps:

- it takes the step that sends a message or a signal later, where no process can
  tell. That is a run that the program has on the BEAM without any help, and the
  verdict is `REPRODUCED`;
- where that is not enough it keeps a message that the program sends with `send`
  (to a pid, a name or an alias), `GenServer.cast` or `GenServer.reply`, and
  sends it at the step in which it arrives. It never lets one overtake an earlier
  message or signal of the same process to the same receiver, which the BEAM does
  not do either. Then the verdict is `REPRODUCED WITH DELAYED MESSAGES`. An exit
  signal, a `DOWN`, the reply that a callback returns and the request of a call
  cannot be kept.

`REPRODUCED WITH DELAYED MESSAGES` says that Erlang allows the violation, not that
your node shows it. Erlang guarantees that the signals of one process to
another arrive in the order in which they were sent, and nothing more. A
current OTP gives more on one node: a message is in the queue of its receiver when
`send` returns. So this program may do its bad run rarely or never:

```elixir
# bob
send(alice, :m)
:ets.insert(table, {:sent, true})

# alice: sees the row, and has no message
[_] = :ets.lookup(table, :sent)
receive do :m -> :ok after 0 -> :nothing end
```

A receiver with `message_queue_data: :off_heap` has been seen to get the
messages of two senders in another order than that in which they were sent.
Code that relies on the message being there relies on this implementation and not on the
guarantee.

A trace in which neither is possible is refused with the step, for instance a `DOWN`
that arrives after the message of another process that had its own `DOWN`
of the same death. The BEAM may have that order; the script cannot force it.
A signal that is still on its way when the trace ends is in a mailbox on a real
node. If the property is an Elixir function the script asks it for the
mailboxes without the signal and with it, and ends with `COULD NOT REPLAY` if the
violation is gone with it.
With `nodes:` and `async_signals: :all` together there is no script.

`REPRODUCED` does not say that every transition of the trace was
confirmed. With `nodes:` it says that the violation was seen on real
nodes, together with the steps and the end as far as the script looks at
them; the guide [Distributed scenarios](distributed_scenarios.md) lists what it does not look at.
On one node it says that the processes ended as the scenario's `replay:`
entry expects. The script does not ask for the property and does not
compare the steps, so the entry has to name something that only the
violation gives: with `replay: [alice: {:ok, :ok}]` the lost update of
[Getting started](getting_started.md) is `REPRODUCED` too, and the repaired program returns
the same.

### Keeping a counterexample as a regression test

```sh
mix gla.check examples/counter/lost_update.exs --export-test test/lost_update_test.exs
mix test test/lost_update_test.exs
```

The first command still exits with status 1 for the counterexample. It
writes a test only for a counterexample, takes one scenario and never
overwrites an existing file. The test should fail until you repair the
client. For the counter, replace the read and write with one call to
increment the counter.

Keep the scenario alongside the test in your project. The test loads the
current scenario by a relative path, so edits to its properties or bounds
also change the test. It checks the model exhaustively, even if a random
search found the bug. It uses the scenario's own time limits and worker
count. Any violation, incomplete search or missed coverage fails the test.
Use `--replay` to try the particular execution on the BEAM.

### Following a step back to its source

Use `--diagnose` for the recorded predecessors of the final trace step.
With `--diagnose-html`, open `diagnosis.html` in the run directory.
Each column follows a process. Select any step to highlight its predecessors,
filter out the other steps, or follow a labelled link to the earlier event.
Step numbers and locations refer to the original trace. On several nodes
the headings include the process placement from the scenario.

The graph follows process order, creation and exit, mailbox entries,
in-flight signals, timers, links, monitors and changes to connection
records. It tracks repeated identical messages by queue position.
A send to another node can have two edges, one to delivery and one from
delivery to the receive. If a queue change obscures the source, the
report marks the gap. A call to a dead local pid follows its exit.
For local `Task.async`, the graph follows the monitor alias to the worker.
A `task_reply` or `task_down` edge identifies the queued reply or DOWN
that the owner consumed, even when it awaited two tasks in reverse order.
A lookup of a local atom name follows changes to its live registration on
that node. A persistent term read follows the most recent recorded change
of that key on the same node. A `demonitor` with `:info` follows changes to
the caller's monitor with that reference. A remote call or monitor of a
pid follows the last recorded connection change between the two nodes.
A negative `Process.alive?/1` check follows the peer's exit. A timer read
or cancellation follows the last change to that timer, including its
firing. A call to `nodes()` follows the most recent changes to the node's
links, and a remote mail delivery follows the reconnect it used.
Clock-driven timeouts follow the clock, and a remote call interrupted by
a disconnect follows its DOWN message. A disconnect can discard monitors
without depending on their creation. This is a partial history.
A final law can read several processes, and the graph cannot tell which
facts the law read.

With `shared_ets: true`, diagnosis can show the table and key used by
`:ets.lookup/2`, `:ets.lookup_element/3` and `:ets.member/2`. For a `:set`,
an `ets` arrow points to the last recorded change of that row, including a
deletion. When different processes read after the same recorded change,
the text also lists those reads across the whole trace. This can help
spot a lost update. Writing an identical row leaves no visible change. The graph
keeps the gap mark because other accesses can share a step. Only a read
that ends a step carries a label. Checks with custom TLA+ properties,
refinement or `:no_unexpected_messages` keep the original trace format
without these labels.

An unresolved origin means another step may have contributed to the
result even if the graph shows an arrow for process order or delivery.
The graph marks operations it cannot account for, including name lookups
and registration, links, monitor operations, remote calls, shared ETS
accesses, `:global`, `:pg` and `:persistent_term`. It also marks unfamiliar
trace operations by default. These marks can appear even when there was
no race. For instance, a lookup may have read the initial registration.
If the final step has an unresolved origin and no recorded predecessors,
the text report shows the full trace for context.

### Comparing two call orders

Run `mix gla.check examples/counter/lost_update.exs --diagnose`. In the
failing trace Alice and Bob each read 0, then each writes 1. In a separate
search TLC finds a completed execution with just one pair of calls reversed.
Alice writes 1 before Bob reads. Bob now reads 1 and writes 2. The report
shows the callback source lines and uses the original step numbers in both
orders. Use `--diagnose-html` for the same comparison side by side in
`diagnosis.html` in the run directory.

TLC tries orders that preserve each caller's own sequence. A passing
execution reaches a successful end and satisfies the failed property
throughout. Distance counts reversed pairs of server calls. The last line
keeps only enough ordering constraints from the failure to exclude every
passing execution found. In the counter example both reads precede the
other client's write. Dropping either constraint admits a passing order.
This slice concerns completed executions with those calls. Other choices
can still matter. The original counterexample and the command's exit
status stand.

Order comparisons require an exhaustive search with node steps apart.
The call comparison covers local and remote calls with a failed TLA+
invariant, an Elixir `invariants:` entry or a `finally:` law. Scenarios
with `cover:` and `cover_finally:` are supported. The comparison checks the
violated property. It does not rerun the separate coverage searches.
It needs two to six direct synchronous
calls from multiple clients to one GenServer, with no other receives.
It recognizes reads (`:read`, `:get`) and replacements (`{:write, value}`,
`{:put, value}`, `{:set, value}`) of the whole state, or `{:get, key}` and
`{:put, key, value}` on one existing atom or integer key. It checks the
messages, replies and state changes. It requires an `:ok` reply to a write,
since a refused write can leave the requested value in place. Two clauses
can implement the same call on different lines. Each execution shows its
own source lines.
If a caller changes a request or makes fewer or more calls, TLC records
whether the property held on those completed runs. It records that result
for unsuccessful ends too, including a crash under `allow_crash: true`.
When any of these ends were excluded, the report omits the nearest-order
claim and the list of constraints. A run in which a client never ends,
because it waits for a message that does not come or loops, is not
recorded: the comparison is among runs that end. An invariant can fail before a client
has made all its calls. If no successful completion matches the failing
calls and values, the report says so. It also skips the explanation if the
search is incomplete, the original call order can also pass, or no passing
execution is found.

The additional TLC searches share a budget of 15 seconds, or the
scenario timeout if shorter. When time runs out the report gives the
reason and retains the original trace and verdict.

### Comparing message arrivals

For an invariant or final law in an exhaustive search, including on two
or three nodes, GLA+ can also compare arrivals. It tries each eligible
mailbox until it finds a passing swap or runs out of time. A mailbox needs
two to twelve distinct messages or casts carrying atoms, integers or
tuples of these. It asks TLC to enforce the original order and each
adjacent reversal without a recorded dependency between those deliveries.
It reports an alternative only if the original order fails again, no
passing run with that order was found in the comparison and a swapped
order reaches a successful end. Only executions with those
exact arrivals are compared. Other steps can change. A passing example
does not establish that swapping those deliveries always fixes the bug.
The graph is available even when no comparison applies.

## A pass

A pass is a bounded check, not a proof. It covers:

- **This scenario.** Two clients, not three; these arguments, not
  others.
- **These bounds.** Integers, mailbox lengths, timer firings and
  started processes within the bounds. Going beyond one is
  `inconclusive`, so a pass never hides it.
- **The assumptions the result lists** (`result.assumptions`, and the
  manifest in the run directory). The ones that matter most:

| Assumption | What it leaves out |
|---|---|
| Delivery. The line is made from the scenario. One node: one mailbox per receiver, a message is in it when it is sent, so messages of different senders arrive in the order in which they were sent; with `async_signals: :all` a message is on its way, and only the order of one sender to one receiver is kept. With `nodes:`: the nodes and which of them are linked at the start (and `auto_connect: false` if set); on a node the same as with one node; between two nodes a message is on its way for any number of steps, messages of one sender to one receiver arrive in the order they were sent, and one can be on its way when the link goes; a link goes or comes only where the scenario's code says so (`Node.disconnect/1`, `Node.connect/1`, a node that stops). | Without `async_signals: :all`, a message that arrives after a later one of another process (the BEAM shows it with off-heap queues); on one node, distribution; with `nodes:`, nodes other than the scenario's and a link that fails on its own. |
| A process dies only by its own code or by an exit signal from a process of the scenario; with `nodes:` also when a process of the scenario stops its node (`GlaPlus.Node.stop/1`, a halt) | Crashes injected from outside, the VM running out of memory. |
| Time: by default not modelled; a timer may fire at any moment, a bounded number of times | With `clock: :quiet` code takes no time; with `clock: true` time may pass anywhere, which is expensive. |
| A call with a finite timeout waits, unless `max_call_timeouts` allows timeouts | Timeouts of `GenServer.call` by default. |
| Properties see the states between steps: the state of a server as of its last return, results of clients, which processes are alive or have ended and why, mailboxes, links, monitors, the processes started during the run, and what the scenario's view functions read | A callback that is half done. |
| Stubs | Whatever the real function does that the stub does not. See the guide [Stubs](stubs.md). |
| `:erlang.module_loaded/1` is `true` for the modules of the scenario and of the libraries the model has; for another module the check stops | A run in which such a module is not loaded yet: the model has no load state. (A stub can give another answer.) |
| Logger calls are skipped | Whatever a log handler would do. |
| Task streams use a model struct that implements Enumerable | Code that inspects the representation of the stream before enumerating it. |
| Stacktraces are partial | Failed map lookups and replacements retain their BIF arguments so a rescued `KeyError.term` contains the map. A program that inspects caller frames, source locations, or the module, function and arity of a `FunctionClauseError` can observe missing information; so can one that reads the message of the `ArgumentError` of a failed BIF, which is "argument error" in the model and the BEAM's longer text ("errors were found at the given arguments: ...") on the BEAM. |
| A message sent through an alias is lost if the alias ends before the receiver gets to a receive, or kept if it gets there first | Nothing: both happen on the BEAM. |
| Enumeration order depends on the keys | Maps with more than 32 integer keys use traversal ranks from the running BEAM. The rank table covers integer literals and up to 4096 consecutive integers within the scenario bounds. A computed key outside the table stops the check. Other maps use key order. For keys that are atoms the BEAM's order is the one in which the atoms were made (`%{b: 1, false: 2}` lists `false` first), the model's is alphabetical: a program whose result depends on the order of two atom keys can differ. |
| A hash table has an unknown, fixed bucket layout | When an unbound `:ets.select/3` scan or its continuation fills the last batch exactly, the model explores both `:"$end_of_table"` and a continuation that returns `:"$end_of_table"`. Scans of the same table agree on which keys can occupy the last bucket. A particular VM may allow only one result for the given keys. The model remembers the placement even across deletion and reinsertion of the same key. Scanning *n* keys individually can therefore produce 2ⁿ combinations. With `ets_select: :continuation`, the checker skips the immediate ending for these ambiguous batches and marks the result non-exhaustive. Bound keys, short batches and ordered sets are unchanged. Resizing is outside this assumption. When the code cannot take a choice, an ambiguous batch stops the check as unsupported. |
| Without `shared_ets`, a table is used by its owner only (a use by another process stops the check) | With it every use of a table that others can see is a step of its own (`:ets.info`, `:ets.whereis`, the creation of a named table and a use that fails are uses too), also inside a `try` and inside a closure the code calls. Where uses of tables run inside code that is not cut into steps (a closure that a library function calls from an expression), they stay one step; a pass that met such a step is `not exhaustive` and says "several uses of shared tables ran as one step". A lookup of a name (`Process.whereis/1`) in such code is treated the same way. |
| `node_steps: :together` (only when the scenario asks for it) | The states between the steps a process of a node takes together are not visited. See [Distributed scenarios](distributed_scenarios.md). |

## Models of libraries

OTP and Elixir behaviours run from their own source: `supervisor`,
`DynamicSupervisor`, `Task`, `sys`, `gen`. Three are written for the
model instead, because their own code is built on machinery the model
has no use for: `Registry`, `:pg` and the locks and names of `:global`
(`lib/gla_plus/models`). They are compared with the BEAM case by case
in the tests, and the ones that work across nodes with real `:peer`
nodes; what they leave out stops a check as unsupported. For `Registry`
that is listeners, `select` and `match`, `dispatch` with
`parallel: true`, `keys: {:duplicate, :key}` and `{:duplicate, :pid}`,
one process with the same `:duplicate` key twice, and, in a `:duplicate`
registry with `partitions:` above 1, `lookup/2` and `dispatch/3` of a key
that several processes have: their order depends on the partition each
pid is hashed to.
A name `{:via, module, name}` is modelled for `Registry` and for the modules
of the scenario (`files:`, `modules:`). Of those the functions
`whereis_name/1`, `register_name/2`, `unregister_name/1` and `send/2` run as the
code they are, in the process and at the point at which OTP calls them: a new
server registers itself before its `init/1`, and takes the name away only if
`init/1` gives no server. So a name of a `PartitionSupervisor` needs
`modules: [PartitionSupervisor]`. With another module, with `:global`, or with one
that lacks the function that is needed, the check stops where the name is used,
and says which module and which function. Or write the lookup out in the
client (`GenServer.call(PartitionSupervisor.whereis_name({sup, key}), request)`),
or use `{:global, name}` for a name of `:global`.
`persistent_term`, `counters` and `atomics` are kernel state.

## Floats

By default a float stops the check as unsupported. With `floats:
:fractions` a float is an exact fraction: `0.1 + 0.2 == 0.3` holds,
which it does not for doubles. A result then holds for that arithmetic
and the result line says so. Use it when the program's floats are
ratios and thresholds whose rounding does not decide anything; do not
use it to check code whose behaviour depends on rounding.

## What has been run

Later checks of libraries and of OTP and Elixir's own code are the
[verification campaigns](https://github.com/lukaszsamson/gla_plus/blob/main/campaigns/README.md);
this section has the earlier ones and the census.

The census of open-source applications says how much process code the
compiler translates. It is a static count, and it has two readings. The
figures are from the census run of 2026-11-25
([docs/SURVEY_OSS.md](https://github.com/lukaszsamson/gla_plus/blob/main/docs/SURVEY_OSS.md));
it has not been run again since.

| 35 infrastructure applications (2026-11-25) | entry points | whole modules |
|---|---|---|
| a module, with what it calls elsewhere in its application stubbed | 96% | 116 of 129 |
| calls followed through the application, nothing stubbed | 83% | 99 of 129 |

Floats are counted as not translated in both. These are the protocols
that have actually been checked, each unmodified. Every pass in the
table is a bounded check of the scenarios named in the tests, under the
assumptions they list; "real nodes" means the same steps were run on
`:peer` nodes and showed the model's outcome. The step numbers refer to
the development notes
([docs/STEP41.md](https://github.com/lukaszsamson/gla_plus/blob/main/docs/STEP41.md)
for steps 41 to 105) and to the tests `test/stepN_*_test.exs`, whose
moduledocs have the scenarios, the replacements and the numbers.

| Library | What runs | What was checked or found | Replaced by the scenario |
|---|---|---|---|
| Phoenix.Tracker (phoenix_pubsub 79d97f0) | `State`, three `Shard` processes | a live presence is never lost; counterexample, reproduced on the BEAM | Phoenix.PubSub (a model in Elixir), the clock |
| Phoenix.Tracker.State (step 86) | replicas whose merges the checker orders | phoenix_pubsub #148 and #214 as searches: the crash of a leave, the lost presence, two replicas that disagree; each schedule found runs on the BEAM with the same end | nothing of `State` |
| db_connection | `Ownership.Proxy`, `Holder`, `ConnectionPool`, `Connection`, and the tree: `Watcher`, `DynamicSupervisor`, the pool's supervisor | no grant after the deadline (#357), late deadline timeout (#355); a connection killed while held is replaced; the pool's death cleans up | telemetry, the clock, the database callback module |
| NimblePool 1.1.0 | the pool | a client killed at any moment never costs the others the worker; a mutant deadlocks, replayed on the BEAM | nothing |
| cowboy 2.14.0 | `cowboy_loop` with OTP's `sys` | suspend, resume, get_state, terminate | the transport |
| GenStage 1.3.2 (steps 159, 161, 163 and 164) | manual demand across two nodes, overflow, consumer replacement, endpoint death and reconnect. On one node, two competing subscribers, broadcast and partition dispatch, and a producer-consumer feeding a ConsumerSupervisor | real runs are only required to fall inside the model's set of outcomes; they were not required to show each of them. Two modelled outcomes of step 163 were never seen in 15 real runs each: the event that is lost when the link is cut after its dispatch, and `:noproc` (instead of `:killed`) as the reason in the producer side's `:DOWN` for the watched consumer that was killed. Asking on a cancelled tag strands the backlog. Broadcast stalls if a subscriber withholds demand | nothing of GenStage |
| Horde 0.10.0, `Horde.Registry` (step 168) | one replica: its supervisor, `RegistryImpl`, the ETS tables, and DeltaCrdt's `CausalCrdt` and `AWLWWMap`. One client registers a key, looks it up, registers it again and unregisters it | a duplicate is rejected, and registration and removal reach both stores. Observed: a lookup right after a successful registration can still miss the key, because `register` returns before the registry has written the CRDT's diff to its table. Horde has worked this way by design since 0.9.0. The checked end states are the two that follow from it (missed and found); 51 real runs per test stay within them. Several replicas, a peer's updates and repair are not covered | the clock, the replica's random id, the periodic timers, telemetry, and the MerkleMap index used to synchronise with peers |
| Finch 0.21.0 | `HTTP1.Pool` over NimblePool, with its metrics | a client killed with the connection: the next is served and the count of connections in use is right; a mutant is caught | the connection (Mint), telemetry, the clock |
| Phoenix.PubSub (79d97f0) | `Supervisor`, `PG2`, `PG2Worker` on one node | subscribe, broadcast, broadcast_from; a broadcast racing a subscription | `Module.concat/2`, `phash2/2` (one broadcast group) |
| Oban 2.22.1, `Oban.Peers.Global` (step 87) | a peer on each of two nodes, with `:global` locks | never two leaders while connected; two after a partition; after a heal both go on leading until the next election, and two elections at the same moment both resign. Real nodes do the same | telemetry, `Oban.Notifier`, the random part of the election interval |
| Highlander e35ad71 (step 92) | a Highlander on each of two nodes, with `:global` names and its supervisor | connected, a stopped owner, and a partition that heals with a child without a name: one child at the end. With a child that has a `:global` name: a run that ends with no child and no Highlander after a heal, and a crash of the Highlander that takes over from a killed owner; with no name a killed owner gives two children at once. Two real nodes show all three | nothing of Highlander |
| phoenixframework/group 054b6cc, `Group.Replica.Data` (step 90) | one process, every request chosen by the checker | three properties of the project's own TLA+ models (counts and reverse index equal the rows; nothing unapplied is pruned and no gap is left; a lane is enabled only with the newest authority), for small bounds; each fails on a copy with one guard removed. No fault was found | nothing of Data |
| group 054b6cc, `Group.Replica` on two nodes (steps 94, 95, 97) | a shard on each node; joins, leaves, deaths, registrations of one key on both sides, partitions and heals, a shard started again, a node's tables and generation started again | the passes listed in the tests' moduledocs; one run ends with the sides apart: a join made before the peer has the shard's hello is dropped and arrives with the next anti-entropy turn, and two real nodes show the same delay. Copies with one change are found | the anti-entropy timer held, the clock (`System.monotonic_time/1` is 0, so no lease ends), snapshots and named clusters by stubs that raise when reached, `GenServer.call` to `Data` done in the shard |
| group 054b6cc on three nodes (step 98) | a shard on each of three nodes, links made one after the other | joins, leaves and registrations with one outcome each, shown on three real nodes. Observed: two nodes register "k" while apart, the later one unregisters it, then the link comes; the earlier registrant is sent `{:group_registry_conflict, "k", meta}` and "k" is nobody's on both nodes. Real nodes do the same ([withdrawn_registration.exs](https://github.com/lukaszsamson/gla_plus/blob/main/docs/upstream_repro/group/withdrawn_registration.exs)). Whether this is intended is for the maintainers; nothing has been reported | as for two nodes |
| group 054b6cc with a node that starts again (steps 101 to 103) | a shard on each node, b stopped and started under its name, on two and three nodes | the new generation has the same integer as the old one (as on real nodes, step 103), and `nodedown` keeps the two apart; members and registrations as the moduledocs list, each with one outcome, shown on real nodes. No fault was found in Group. Step 102, observed: when a shard of a ends with the `nodedown` of b unread and is started again, a shows the old b's member and registration and not the new ones; on real nodes this lasted the lease timeout (15 s by default) counted from the shard's start, and then healed by itself ([shard_restart_while_peer_restarts.exs](https://github.com/lukaszsamson/gla_plus/blob/main/docs/upstream_repro/group/shard_restart_while_peer_restarts.exs)). The model shows the same state; in it no lease ends, except in one scenario that moves the shards' clocks by hand for one order of anti-entropy turns, where it heals. The 15 s are the real nodes' figure, not the model's. Whether this is intended is for the maintainers; nothing has been reported | as above; in step 102 one scenario moves the shard's clock by hand |
| group 054b6cc, two published issues (step 104) | as above | Issue [#32](https://github.com/phoenixframework/group/issues/32): with the answer of `Data` a step of its own, killing the shard at any moment after the peer's connect finds the issue's outcome (a law fails); with the two requests to `Data` in one step, as in steps 94 to 101, the same search passes, so a pass there did not cover a kill between them. Two real nodes with a copy that stops the shard between the two requests show the same. Issue [#33](https://github.com/phoenixframework/group/issues/33): the model has one shard a node and is given the row of the second shard's lane by hand; with it the translated code reproduces the issue's sequence, without it the law holds. Not a model of two shards | as above, plus the second lane's row for #33 |
| group 054b6cc, `Data` as a process of its own (step 109) | `Group.Replica.Data` as the GenServer it is on a node, owning every table; the shards read the tables and call it | the stub of `GenServer.call/3` of the rows above is gone: a kill of a shard between two requests to `Data` and a second shard on a node are in the search. Nothing was unsupported; the searches are larger, as the notes list | as above, without the `GenServer.call` stub |
| group 054b6cc, a registration taken back, by both repair paths (step 125) | two nodes apart; a registers "k", b registers and unregisters it, the link is made | the same law (`live_owner_kept`) in three scenarios, each with `cover_finally:` saying which repair path was taken. Repaired by a snapshot: a keeps "k". Repaired by b's journal: "k" is nobody's and a is sent `{:group_registry_conflict, "k", _}`. So the outcome depends on the path, and real nodes show both ([withdrawn_registration.exs](https://github.com/lukaszsamson/gla_plus/blob/main/docs/upstream_repro/group/withdrawn_registration.exs), cases 4 to 6). Whether this is intended is for the maintainers; nothing has been reported | the anti-entropy timer and the clock, as above |

On one node the PG2 adapter of Phoenix.PubSub has nothing to forward:
that path is not checked. Several of the Group scenarios need many
minutes of TLC each; some searches that were tried did not end and are
listed as such in the notes.
