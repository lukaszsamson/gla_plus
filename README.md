# GLA+

GLA+ finds concurrency bugs in Elixir and Erlang processes. You give it
your modules as they are, unmodified, and a small scenario: which
processes exist, what the clients do, and what has to hold. It tries the
orders in which those processes can take their steps, within stated
bounds, and shows you a schedule that breaks the property. It can also
put the processes on two or three nodes that lose and regain their
connections, stop and start again.

You do not need to know TLA+. Underneath, the modules' Core Erlang is
compiled to TLA+ and explored by the TLC model checker; properties can
be ordinary Elixir functions.

Status: a research prototype, released as a 0.1 beta. A pass is a
bounded check of one scenario under stated assumptions, not a proof.

## What it finds

Findings in code that was not changed for the check, each also seen on
the BEAM. The versions and the conditions are in the linked pages.

- A full `Task.Supervisor` (`max_children` below `max_concurrency`) can
  make the caller of `Task.async_stream` or `async_stream_nolink` wait
  for ever instead of raising
  ([task_stream campaign](https://github.com/lukaszsamson/gla_plus/blob/main/campaigns/task_stream/README.md)).
- Under `one_for_all` and `rest_for_one`, `terminate_child/2` of a child
  whose restart is failing can leave its permanent siblings stopped for
  good
  ([supervisor campaign](https://github.com/lukaszsamson/gla_plus/blob/main/campaigns/supervisor/README.md)).
- In `Phoenix.Tracker.State`, a live presence can be lost depending on
  the order of two transfer acknowledgements (`scenarios/tracker_t1.exs`,
  [docs/STEP9.md](https://github.com/lukaszsamson/gla_plus/blob/main/docs/STEP9.md)).

All campaigns are listed in
[campaigns/README.md](https://github.com/lukaszsamson/gla_plus/blob/main/campaigns/README.md).

## Quick start

You need Elixir 1.19, 1.20 or 1.21 with the matching OTP release (see
[Requirements](#requirements)) and a JDK 11 or newer.

    git clone https://github.com/lukaszsamson/gla_plus
    cd gla_plus
    mix deps.get
    mix gla.check examples/counter/lost_update.exs --replay

Two clients increment a counter by reading it and writing it back:

```
COUNTEREXAMPLE  NoLostIncrement
    1 [counter] returns {:ok, 0}    (examples/counter/counter.ex:6)
    2 [alice  ] calls counter with :read    (examples/counter/counter.ex:15)
    3 [counter] handle_call(:read) from alice, returns {:reply, 0, 0}    (examples/counter/counter.ex:7)
    4 [bob    ] calls counter with :read    (examples/counter/counter.ex:15)
    5 [counter] handle_call(:read) from bob, returns {:reply, 0, 0}    (examples/counter/counter.ex:7)
    6 [alice  ] got reply 0, calls counter with {:write, 1}    (examples/counter/counter.ex:16)
    ...
terminal observations: 1, 2
```

Each line is one step of one process. Both clients read 0 and both write
1, so the counter can end at 1 or at 2. `--replay` also wrote a script
that runs the same schedule on the BEAM:

    elixir _gla/runs/example_lost_update/replay.exs

[Getting started](guides/getting_started.md) goes through the scenario
file, the replay and the repair.

## What a result means

| Result | Meaning |
|---|---|
| counterexample | A schedule that breaks a property, with its steps. |
| pass | No schedule of this scenario, within its bounds and under the listed assumptions, breaks a property. "Not exhaustive" says that something was not explored. |
| `UNSUPPORTED` | A run reached code or a feature that the model does not have. Nothing is said about the program. |
| `INCONCLUSIVE` | A bound or a time limit was exceeded, or no run finishes. Not a pass. |
| `NO VIOLATION FOUND` | A random search found nothing. Not a pass. |
| `NOT COVERED` | The properties held, but no run came to what `cover:` asks for, or a law had nothing to compare. Not a pass. |

The details, the assumptions and the exit statuses are in
[What a result means](guides/what_a_result_means.md).

## Installation

GLA+ is not on Hex yet; a Hex release may follow. Add the tag of the
beta to `deps/0` in `mix.exs` as a git dependency and run `mix deps.get`.

```elixir
{:gla_plus,
 github: "lukaszsamson/gla_plus", tag: "v0.1.0-beta.4", only: [:dev, :test], runtime: false}
```

This documentation describes the main branch. What is newer than the tag
is under "Unreleased" in the
[changelog](https://github.com/lukaszsamson/gla_plus/blob/main/CHANGELOG.md).

Add `_gla/` to `.gitignore`: runs are written there. See
[Getting started](guides/getting_started.md#in-your-own-project) for a
scenario that uses your compiled modules.

## Requirements

Elixir 1.19 on OTP 27, Elixir 1.20 on OTP 28 or Elixir 1.21 on OTP 29:
these three pairs are supported and tested (1.21 as 1.21.0-rc.0 until
its release). A JDK 11 or newer. Nothing else: `tla2tools.jar` (TLC
1.7.4) is fetched on first use into the user's cache directory and
installed only when its SHA-256 is the pinned one.
[Commands and environment](guides/commands.md#environment-variables) says
how to choose the `java`, the jar and the JVM options.

## Guides

1. [Getting started](guides/getting_started.md): the counter example
   from scenario to replay to repair; GLA+ as a dependency of your
   project, in an umbrella.
2. [Scenarios and properties](guides/scenarios_and_properties.md): every
   scenario option, the bounds, properties as Elixir functions, the
   checks by name, the laws, refinement, and properties in TLA+.
3. [Distributed scenarios](guides/distributed_scenarios.md): two and
   three nodes, partitions, nodes that stop and start again, `:pg`,
   `:global`, and how the model was compared with real nodes.
4. [Stubs](guides/stubs.md): replacing what the model cannot run, and
   what a stub can cost.
5. [What a result means](guides/what_a_result_means.md): what a pass
   covers and what it does not, the assumptions, and the libraries that
   have actually been checked.
6. [Commands and environment](guides/commands.md): every mix task, switch
   and environment variable.

## What is modelled

Language: pattern matching, guards, maps, closures (with effects too,
also when handed to `Enum`, `:lists` and `:maps` functions), recursion
with effects in any position, `try`/`rescue`/`catch`/`after` around
code with effects, binaries (segments of bytes and of bits, little-endian
and signed integers, code points, common `String` functions), improper
lists, calls whose target is a value (`apply`, a module or function name
in a variable; a call from outside a module finds its exported functions
only), the `Enumerable` protocol for lists, maps, ranges,
MapSets, functions and streams, also streams whose functions have
effects (a `receive` in the function of `Stream.resource/3`, a send in
the one of `Stream.map/2`).

Runtime: GenServer (with `handle_continue`, idle timeouts,
`terminate/2`, call timeouts within a budget, `stop`), gen_statem (with
state enter calls), `receive`, links, exit signals, monitors, aliases,
timers, a clock, names, the process dictionary, ETS with match
specifications (shared between processes with `shared_ets: true`),
`persistent_term`, `counters`, `atomics`, `:ets.whereis/1`, the
application environment as the scenario gives it (`app_env:`), group leaders
(`group_leader/0,2`; the one a run starts with can be read and handed
on, not written to). Processes started during a run: `spawn`,
`GenServer.start_link`, `:gen_statem.start_link`, with the options `name`,
`timeout` and `spawn_opt` (what has an effect that the model lacks, such
as `max_heap_size`, stops the check, and so do `debug` and
`hibernate_after`). A start with
`timeout:` and `GenServer.stop/3` with a finite timeout: with
`clock: :quiet` the timeout happens when its time has come; without a
clock it may happen at any moment while the caller waits (a start's
only as often as `max_call_timeouts` allows). Logger calls are skipped
(see the guide "Stubs").

Libraries from their own source: `supervisor` (all strategies, children
added and removed while it runs), `DynamicSupervisor`, `Task`,
`Task.Supervisor`, `sys`, `:queue`, `:dict`, `Enum`, `Stream`, `Map`,
`Keyword`, `URI`, `Regex` and friends. `Regex` is Elixir's module with
a matcher of the model's underneath, compared with `:re.run/3` on
450,000 generated cases; what the matcher does not have (lookbehind,
`\p{..}`, text that is not ASCII with `u`) stops the check, and so
does a pattern that it is not sure PCRE accepts. `gen_server`'s call in
two halves (`send_request/2`, `wait_response/2`, `receive_response/2`,
`check_response/2`), with timeouts: after the timeout of
`receive_response/2` a late reply is dropped, after that of
`wait_response/2` it is kept, as on the BEAM. The request collections of
`gen_server` and `gen_statem` (the `reqids_*` functions) are OTP's own
code, translated when the scenario names it: `modules: [:gen_server,
:gen]`, or `[:gen_statem, :gen]`; no stub is needed. As models written for the
checker: `Registry` (also as `{:via, Registry, _}` names), `:pg`, the
locks and names of `:global`. Of a name `{:via, module, name}` with a
module of the scenario the module's own functions are called, as OTP calls
them; with any other module the check stops.

Nodes (`nodes:`, two or three): sends to a pid or to `{name, node}`,
`GenServer.call` and `GenServer.cast` to a server on another node,
monitors and links between processes of two nodes, remote
`GenServer.stop` and `Supervisor.stop`, `GenServer.multi_call`,
`GenServer.abcast`, `:erpc` calls, casts, multicalls and request collections,
selected `:rpc` calls, unlinked `Node.spawn`, `Node.list/0,1`,
`Node.connect/1`, `Node.disconnect/1`, `Node.monitor/2`,
`:net_kernel.monitor_nodes/1,2`, `:pg` scopes and monitors, `:global`
on two or three nodes, links between nodes that are there or not at the start
(`links:`, `auto_connect: false`), a node that stops and starts again
(`GlaPlus.Node`, `restart:`). See the guide "Distributed scenarios".

## What is not modelled

- More than three nodes. With two nodes, `:global` needs
  `auto_connect: true` and an initial link. With three, names are local
  by default. Use `connect_all: true` for shared names on three nodes
  and OTP's extra disconnects during a partition. No `:global` after
  a node has stopped.
  Remote `Node.spawn` with cuts or halts, `:erpc` absolute timeouts,
  `Node.list(:known)`, node monitor options beyond
  the `node_type` keyword and a distributed `Registry`. A node stops and starts again only when a
  process of another node says so (`GlaPlus.Node.stop/1`, `start/1`);
  a stop is a halt, not a shutdown; a process that stops its own node
  stops the check. See "Distributed scenarios" for the limits of the
  two-node and three-node models.
- Floats, unless the scenario asks for them as exact fractions
  (`floats: :fractions`).
- A stream of tasks (`Task.async_stream`) that is zipped with another.
- Bitstrings that do not end at a whole byte.
- `sys` requests other than `get_state` and `terminate`.
- `erlang:md5/1` and the other hashes, I/O (`IO.puts/1`, a message to
  the group leader), a URI with an IPv6 address in `URI.new/1`; the
  functions of `String` that count graphemes, for text that is not
  plain ASCII.
- The clock without `clock:` in the scenario (`System.monotonic_time`
  stops the check), and the wall clock in any case
  (`System.system_time`, `DateTime.utc_now`): a stub is needed.
- `Registry.lookup/2` and `dispatch/3` of a key that several processes
  have, in a `:duplicate` registry with more than one partition.
- The `reqids_*` functions of `gen_server` and `gen_statem` without
  `modules:` as above (those of `:erpc` are built in). The
  [requests campaign](https://github.com/lukaszsamson/gla_plus/blob/main/campaigns/requests/README.md)
  uses them.
- `:gen_server.send_request/2` to a server given as `{name, node}`:
  give a pid or a registered name.
- `Process.info/2` of `:monitors`, `:monitored_by`, `:messages`,
  `:message_queue_len` and `:status`, `:links` of another process, and
  `Process.registered/0`.
- Atoms a library makes at run time have to be written somewhere in the
  scenario's code.

Reaching one of these stops the check as `unsupported`; it does not
pass. A call to a function of a module that is neither translated nor
stubbed (`:telemetry.execute/3`, for example) does the same, and names
the function.

## How it works

1. Core Erlang is read from the modules' debug info (`GlaPlus.Loader`).
2. `GlaPlus.Compiler` turns callbacks and client functions into TLA+
   definitions. Pure code becomes one expression; every effect
   (`GenServer.call`, `cast`, `reply`, `send`) ends an action. Functions
   the model should not run (network, clock) are replaced by stubs written
   in Elixir (`stubs:` in the scenario).
3. `priv/tla/GlaKernel.tla` is the hand-written runtime: mailboxes, the
   GenServer and gen_statem loops, call/reply, `receive`, links, exit
   signals, monitors, timers, and the nodes with their links.
4. TLC explores every interleaving. The result is a counterexample, a pass,
   `unsupported` (reachable code that cannot be translated) or `inconclusive`
   (a bound was exceeded, or a pass would have been vacuous).

Scenario code can call `GlaPlus.Model.choose(options)`; the checker explores
every option.

## Scenarios in the repository

These are in the repository's `scenarios/` directory. They are not among
the files of the package (a git dependency has them, as
`deps/gla_plus/scenarios/`).

| Scenario | Expected |
|---|---|
| `two_increments.exs` | counterexample: lost update |
| `two_increments_fixed.exs` | pass |
| `ping_pong.exs` | counterexample: two servers wait for each other |
| `ping_pong_fixed.exs` | pass |
| `relay_race.exs` | counterexample: a call overtakes a relayed cast |
| `busy_cast.exs` | pass |
| `tracker_t1.exs` | counterexample in unmodified `Phoenix.Tracker.State` (phoenix_pubsub 79d97f0): a live presence is lost depending on the order of two transfer acks. Needs the pinned checkout, which the tests fetch into `_gla/upstream` |
| `tracker_lossy.exs` | counterexample: the same code with the heartbeat losses chosen by the checker (256 patterns). Passes with two changes to `State.merge/3`, see [docs/STEP9.md](https://github.com/lukaszsamson/gla_plus/blob/main/docs/STEP9.md) |
| `shard_t1.exs` | counterexample on three unmodified `Phoenix.Tracker.Shard` processes, with a model of Phoenix.PubSub written in Elixir. [docs/STEP10.md](https://github.com/lukaszsamson/gla_plus/blob/main/docs/STEP10.md) |

The examples under `examples/` are in the package: `examples/counter`
(one node, the getting-started guide), `examples/single_holder`,
`examples/retry` and `examples/accounting` (two nodes, the distributed guide),
and seven programs that break a law only when they race, with their repairs
("Examples that race" in the guide "Scenarios and properties").

The checkout protocol of db_connection (`DBConnection.Ownership.Proxy` and
`DBConnection.Holder`, unmodified) is checked by
`test/step23_db_connection_test.exs`: it passes on the current code and
finds the late deadline timeout that db_connection #355 fixed on the code
before the fix. See
[docs/STEP14.md](https://github.com/lukaszsamson/gla_plus/blob/main/docs/STEP14.md).
Later libraries (NimblePool, Finch, cowboy, Oban's `Peers.Global`,
Highlander, phoenixframework/group, GenStage and one replica of
Horde.Registry) are listed in "What a result means".

## Development

    mix test                     # the fast tier of GLA+'s own tests
    scripts/check.sh             # format, compile and the fast tier in several VMs
    scripts/matrix.sh            # the full tier on the three version pairs
    scripts/upstream.sh          # checks of other projects' code: optional, not a gate
    mix dialyzer

    # generated programs against the BEAM, with a seed of your own
    GLA_FUZZ_PROGRAMS=40 GLA_FUZZ_SEED=7 mix test test/step60_fuzz_test.exs

    # the large campaign of generators (optional; the seed is the date)
    scripts/fuzz.sh

    # compare :apart and :together on generated races and loops (seed 7)
    GLA_FUZZ_RACE=40 scripts/fuzz.sh --race 7

For a repeatable comparison, keep the seed, program count, JVM options
and version pair fixed. Set `GLA_TIMING` and `GLA_STATES` to fresh file
paths before running the command. The first file records wall,
translation and TLC times in milliseconds, TLC run count and the reason
for a fallback. The second records generated and distinct states. Both
append one row per check. Compare verdicts and outcomes before timings.

Some tests start real nodes with `:peer` to compare the model with
them. The
[release checklist](https://github.com/lukaszsamson/gla_plus/blob/main/docs/RELEASE.md)
covers the version matrix, generators, replay checks and package
installation.

The repository also includes the
[design and current plan](https://github.com/lukaszsamson/gla_plus/blob/main/docs/design/HLD_DRAFT_MERGED.txt)
(the plan is at the end), development notes and measurements from
[step 0](https://github.com/lukaszsamson/gla_plus/blob/main/docs/STEP0.md)
through [step 41 onwards](https://github.com/lukaszsamson/gla_plus/blob/main/docs/STEP41.md),
the census of process code in 144
open-source applications
([docs/SURVEY_OSS.md](https://github.com/lukaszsamson/gla_plus/blob/main/docs/SURVEY_OSS.md)),
the scenarios under `scenarios/` and the tests under `test/`.

## Licence

Apache License 2.0, see `LICENSE`.
