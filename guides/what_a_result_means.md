# What a result means

A check ends in one of four ways. Only one of them is a statement about
your program without a condition attached.

| Result | Means | Exit status of `mix gla.check` |
|---|---|---|
| `COUNTEREXAMPLE property` | A schedule that violates the property, as a trace. | 1 |
| `PASS (exhaustive ...)` | Every schedule of this scenario, within its bounds and under the assumptions listed, satisfies the properties, and at least one run finishes. | 0 |
| `PASS (not exhaustive: ...)` | The same for the schedules that were explored; the line says what cut the exploration (a timer budget, a call-timeout budget, table uses that ran as one step). | 0 |
| `UNSUPPORTED text` | A run reached code or a library feature the model does not have. Nothing is said about the program. | 2 |
| `INCONCLUSIVE text` | A bound was exceeded, TLC or the translation ran out of time or memory, or no run finishes (a pass would have been vacuous). | 2 |

## A counterexample

The trace is a sequence of steps of the model. Each step is one process
running until its next effect: a send, a call, a receive, a process
start. A counterexample is a witness in the model. It is a witness on
the BEAM when the model's assumptions hold for the run, which is what
`mix gla.check --replay` is for: it writes a script that runs the same
processes on the BEAM in the order of the trace.

Replay is coarser than the model: a turn lasts until the process waits,
timers fire by the real clock, and scenarios with stubs are not
replayed. When the script cannot follow the trace it says
`COULD NOT REPLAY`; it never reports a reproduction it did not see.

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
| One node, a message is in the receiver's mailbox when it is sent | Distribution, delays between nodes, off-heap queues. |
| A process dies only by its own code or by an exit signal from a process of the scenario | Crashes injected from outside, the VM running out of memory. |
| Time: by default not modelled; a timer may fire at any moment, a bounded number of times | With `clock: :quiet` code takes no time; with `clock: true` time may pass anywhere, which is expensive. |
| A call with a finite timeout waits, unless `max_call_timeouts` allows timeouts | Timeouts of `GenServer.call` by default. |
| Stubs | Whatever the real function does that the stub does not. |
| Task streams use a model struct that implements Enumerable | Code that inspects the representation of the stream before enumerating it. |
| Stacktraces are partial | Failed map lookups and replacements retain their BIF arguments so a rescued `KeyError.term` contains the map. A program that inspects caller frames, source locations, or the module, function and arity of a `FunctionClauseError` can observe missing information; so can one that reads the message of the `ArgumentError` of a failed BIF, which is "argument error" in the model and the BEAM's longer text ("errors were found at the given arguments: ...") on the BEAM. |
| A message sent through an alias is lost if the alias ends before the receiver gets to a receive, or kept if it gets there first | Nothing: both happen on the BEAM. |
| Enumeration order depends on the keys | Maps with more than 32 integer keys use traversal ranks from the running BEAM. The rank table covers integer literals and up to 4096 consecutive integers within the scenario bounds. A computed key outside the table stops the check. Other maps use key order. For keys that are atoms the BEAM's order is the one in which the atoms were made (`%{b: 1, false: 2}` lists `false` first), the model's is alphabetical: a program whose result depends on the order of two atom keys can differ. |
| Without `shared_ets`, a table is used by its owner only | With it, uses inside one closure or one `try` are one step. |

## Models of libraries

OTP and Elixir behaviours run from their own source: `supervisor`,
`DynamicSupervisor`, `Task`, `sys`, `gen`. Three are written for the
model instead, because their own code is built on machinery the model
has no use for: `Registry`, `:pg` and the locks and names of `:global`
(`lib/gla_plus/models`). They are compared with the BEAM case by case
in the tests; what they leave out stops a check as unsupported.
`persistent_term`, `counters` and `atomics` are kernel state.

## Floats

By default a float stops the check as unsupported. With `floats:
:fractions` a float is an exact fraction: `0.1 + 0.2 == 0.3` holds,
which it does not for doubles. A result then holds for that arithmetic
and the result line says so. Use it when the program's floats are
ratios and thresholds whose rounding does not decide anything; do not
use it to check code whose behaviour depends on rounding.

## What has been run

The census of open-source applications says how much process code the
compiler translates. It is a static count, and it has two readings:

| 35 infrastructure applications | entry points | whole modules |
|---|---|---|
| a module, with what it calls elsewhere in its application stubbed | 96% | 116 of 129 |
| calls followed through the application, nothing stubbed | 83% | 99 of 129 |

Floats are counted as not translated in both. These are the protocols
that have actually been checked, each unmodified:

| Library | What runs | Property | Replaced by the scenario |
|---|---|---|---|
| Phoenix.Tracker (phoenix_pubsub 79d97f0) | `State`, three `Shard` processes | a live presence is never lost; counterexample, reproduced on the BEAM | Phoenix.PubSub (a model in Elixir), the clock |
| db_connection | `Ownership.Proxy`, `Holder`, `ConnectionPool`, `Connection`, and the tree: `Watcher`, `DynamicSupervisor`, the pool's supervisor | no grant after the deadline (#357), late deadline timeout (#355); a connection killed while held is replaced; the pool's death cleans up | telemetry, the clock, the database callback module |
| NimblePool 1.1.0 | the pool | a client killed at any moment never costs the others the worker; a mutant deadlocks, replayed on the BEAM | nothing |
| cowboy 2.14.0 | `cowboy_loop` with OTP's `sys` | suspend, resume, get_state, terminate | the transport |
| Finch 0.21.0 | `HTTP1.Pool` over NimblePool, with its metrics | a client killed with the connection: the next is served and the count of connections in use is right; a mutant is caught | the connection (Mint), telemetry, the clock |
| Phoenix.PubSub (79d97f0) | `Supervisor`, `PG2`, `PG2Worker` on one node | subscribe, broadcast, broadcast_from; a broadcast racing a subscription | `Module.concat/2`, `phash2/2` (one broadcast group) |

One node means the PG2 adapter has nothing to forward: that path is not
checked.
