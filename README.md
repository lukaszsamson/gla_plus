# GLA+

Model checks how Elixir/OTP processes interact. The modules under test
are ordinary, unmodified Elixir or Erlang: their Core Erlang is compiled
to TLA+, and the TLC model checker explores every order in which the
processes can take their steps.

    mix gla.check examples/counter/lost_update.exs --replay

```
COUNTEREXAMPLE  NoLostIncrement
    1 [counter] returns {:ok, 0}    (examples/counter/counter.ex:6)
    2 [alice  ] calls counter with :read    (examples/counter/counter.ex:15)
    3 [counter] handle_call(:read) from alice, returns {:reply, 0, 0}
    4 [bob    ] calls counter with :read
    5 [counter] handle_call(:read) from bob, returns {:reply, 0, 0}
    6 [alice  ] got reply 0, calls counter with {:write, 1}
    ...
terminal observations: 1, 2
```

A scenario says which processes exist, what the clients run, the
bounds, and what to check: a property written as an Elixir function,
a generic check by name (`checks: [:one_outcome]` finds the lost update
above with no property at all), a small specification the code has to
refine (written with TLX or in TLA+), or a predicate in TLA+. The result
is a counterexample with its trace, a pass, `unsupported` (a run
reached something the model does not have) or `inconclusive` (a bound
or a time limit was exceeded). A counterexample can be written out as a
script that runs the same schedule on the BEAM.

Status: a research prototype. A pass is a bounded check under stated
assumptions, not a proof.

## Guides

- `guides/getting_started.md`: the counter example from scenario to
  replay to repair; GLA+ as a dependency of your project, in an
  umbrella.
- `guides/scenarios_and_properties.md`: every scenario option, the
  bounds, properties as Elixir functions, the checks by name,
  refinement, and properties in TLA+.
- `guides/what_a_result_means.md`: what a pass covers and what it does
  not, the assumptions, and the libraries that have actually been
  checked.

Design and roadmap: `docs/design/HLD_DRAFT_MERGED.txt` (the plan is its last
section). Development notes, one per step, with measurements:
`docs/STEP0.md` to `docs/STEP40.md`. Census of
process code in 144 open-source applications: `docs/SURVEY_OSS.md`.

## How it works

1. Core Erlang is read from the modules' debug info (`GlaPlus.Loader`).
2. `GlaPlus.Compiler` turns callbacks and client functions into TLA+
   definitions. Pure code becomes one expression; every effect
   (`GenServer.call`, `cast`, `reply`, `send`) ends an action. Functions
   the model should not run (network, clock) are replaced by stubs written
   in Elixir (`stubs:` in the scenario).
3. `priv/tla/GlaKernel.tla` is the hand-written runtime: mailboxes, the
   GenServer and gen_statem loops, call/reply, `receive`, links, exit
   signals, monitors and timers.
4. TLC explores every interleaving. The result is a counterexample, a pass,
   `unsupported` (reachable code that cannot be translated) or `inconclusive`
   (a bound was exceeded, or a pass would have been vacuous).

## Scenarios in this repository

| Scenario | Expected |
|---|---|
| `two_increments.exs` | counterexample: lost update |
| `two_increments_fixed.exs` | pass |
| `ping_pong.exs` | counterexample: two servers wait for each other |
| `ping_pong_fixed.exs` | pass |
| `relay_race.exs` | counterexample: a call overtakes a relayed cast |
| `busy_cast.exs` | pass |
| `tracker_t1.exs` | counterexample in unmodified `Phoenix.Tracker.State` (phoenix_pubsub 79d97f0): a live presence is lost depending on the order of two transfer acks. Needs the pinned checkout, which the tests fetch into `_gla/upstream` |
| `tracker_lossy.exs` | counterexample: the same code with the heartbeat losses chosen by the checker (256 patterns). Passes with two changes to `State.merge/3`, see `docs/STEP9.md` |
| `shard_t1.exs` | counterexample on three unmodified `Phoenix.Tracker.Shard` processes, with a model of Phoenix.PubSub written in Elixir. `docs/STEP10.md` |

The checkout protocol of db_connection (`DBConnection.Ownership.Proxy` and
`DBConnection.Holder`, unmodified) is checked by
`test/step23_db_connection_test.exs`: it passes on the current code and
finds the late deadline timeout that db_connection #355 fixed on the code
before the fix. `docs/STEP14.md`.

Scenario code can call `GlaPlus.Model.choose(options)`; the checker explores
every option.

## Requirements

Elixir 1.19, 1.20 or 1.21 on OTP 27, 28 or 29 (`docs/STEP38.md` has
what was run on which pair). A JDK 11 or newer: `GLA_JAVA`, or Homebrew's OpenJDK, or
`java` on the path. Nothing else: `tla2tools.jar` (TLC 1.7.4) is fetched
on first use into the user's cache directory and installed only when
its SHA-256 is the pinned one; `GLA_TLA2TOOLS` names a jar of your own.
`GLA_JAVA_OPTS` gives the JVM more options (`-Xmx8g` where a large
model runs out of the default heap).

    mix test                  # includes TLC runs; about 30 min
    mix test --only slow      # the large explorations; about 40 min
    mix dialyzer

    # generated programs against the BEAM, with a seed of your own
    GLA_FUZZ_PROGRAMS=40 GLA_FUZZ_SEED=7 mix test test/step60_fuzz_test.exs

## What is translated

Language: pattern matching, guards, maps, closures (with effects too,
also when handed to `Enum`, `:lists` and `:maps` functions), recursion
with effects in any position, `try`/`rescue`/`catch`/`after` around
code with effects, binaries (segments of bytes and of bits, little-endian
and signed integers, code points, common `String` functions), improper
lists, calls whose target is a value (`apply`, a module or function name
in a variable), the `Enumerable` protocol for lists, maps, ranges,
MapSets, functions and streams, also streams whose functions have
effects (a `receive` in the function of `Stream.resource/3`, a send in
the one of `Stream.map/2`).

Runtime: GenServer (with `handle_continue`, idle timeouts,
`terminate/2`, call timeouts within a budget, `stop`), gen_statem (with
state enter calls), `receive`, links, exit signals, monitors, aliases,
timers, a clock, names, the process dictionary, ETS with match
specifications (shared between processes with `shared_ets: true`),
`persistent_term`, `counters`, `atomics`, group leaders
(`group_leader/0,2`; the one a run starts with can be read and handed
on, not written to). Processes started during a run: `spawn`,
`GenServer.start_link`, `:gen_statem.start_link`.

Libraries from their own source: `supervisor` (all strategies, children
added and removed while it runs), `DynamicSupervisor`, `Task`,
`Task.Supervisor`, `sys`, `:queue`, `:dict`, `Enum`, `Stream`, `Map`,
`Keyword`, `URI`, `Regex` and friends. `Regex` is Elixir's module with
a matcher of the model's underneath, compared with `:re.run/3` on
450,000 generated cases; what the matcher does not have (lookbehind,
`\p{..}`, text that is not ASCII with `u`) stops the check, and so
does a pattern that it is not sure PCRE accepts. `gen_server`'s call in
two halves (`send_request/2`, `wait_response/2`, `check_response/2`).
As models written for the checker: `Registry`
(also as `{:via, Registry, _}` names), `:pg`, the locks of `:global`.

## What is not

- More than three nodes, and `:global` on three; on two or three
  (`nodes:`), exit signals to a process of another node, `:erpc` and
  remote calls, `Node.spawn`, `:pg.monitor`,
  `:net_kernel.monitor_nodes/2` with options. A node stops and starts
  again when a process of another node says so (`GlaPlus.Node.stop/1`,
  `start/1`, with `restart:` for what it has then); a stop is a halt,
  not a shutdown, and `:global` with it stops the check.
  Three nodes are those of `-connect_all false`. The models of two and
  three nodes are younger than the rest: see "Scenarios and
  properties".
- Floats, unless the scenario asks for them as exact fractions
  (`floats: :fractions`).
- A stream of tasks (`Task.async_stream`) that is zipped with another.
- Bitstrings that do not end at a whole byte.
- A start or a stop with a finite timeout; `sys` requests other than
  `get_state` and `terminate`.
- `erlang:md5/1` and the other hashes, I/O (a message to the group
  leader), a URI with an IPv6 address in `URI.new/1`; the functions of
  `String` that count graphemes, for text that is not plain ASCII.
- A `gen_server:receive_response/2` that times out (the BEAM drops the
  late reply); collections of requests.
- Atoms a library makes at run time have to be written somewhere in the
  scenario's code.

Reaching one of these stops the check as `unsupported`; it does not
pass.

## Licence

Apache License 2.0, see `LICENSE`.
