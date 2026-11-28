# GLA+

Compiles Elixir/OTP process code to TLA+ and model checks the interaction
between processes with TLC. Proof of concept.

    mix gla.check scenarios/two_increments.exs

```
COUNTEREXAMPLE  NoLostIncrement
    1 [srv] returns {:ok, 0}    (test/fixtures/counter.ex:6)
    2 [c1 ] calls srv with :read    (test/fixtures/counter.ex:13)
    3 [srv] handle_call(:read) from c1, returns {:reply, 0, 0}    (test/fixtures/counter.ex:7)
    4 [c2 ] calls srv with :read    (test/fixtures/counter.ex:13)
    5 [srv] handle_call(:read) from c2, returns {:reply, 0, 0}    (test/fixtures/counter.ex:7)
    6 [c1 ] got reply 0, calls srv with {:write, 1}    (test/fixtures/counter.ex:14)
    ...
terminal observations: 1, 2
```

The modules under test are ordinary, unmodified Elixir. A scenario
(`scenarios/*.exs`) says which processes exist, what the clients run, the
bounds, and which property from a small hand-written TLA+ file to check.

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

Design and roadmap: `HLD_DRAFT_MERGED.txt`. Results per step:
`docs/STEP0.md` … `docs/STEP14.md`. Census of process code in 144
open-source applications: `docs/SURVEY_OSS.md`.

## Requirements

Elixir 1.21-dev / OTP 28, a JDK 11 or newer (found under Homebrew's
`openjdk@21`, or set `GLA_JAVA`), and `curl` to fetch `tla2tools.jar` on first
use into `_gla/tools`.

    mix test                  # includes TLC runs; about 30 min
    mix test --only slow      # the large explorations; about 50 min

## Scenarios

| Scenario | Expected |
|---|---|
| `two_increments.exs` | counterexample: lost update |
| `two_increments_fixed.exs` | pass |
| `ping_pong.exs` | counterexample: two servers wait for each other |
| `ping_pong_fixed.exs` | pass |
| `relay_race.exs` | counterexample: a call overtakes a relayed cast |
| `busy_cast.exs` | pass |
| `tracker_t1.exs` | counterexample in unmodified `Phoenix.Tracker.State` (phoenix_pubsub 8ebb24e): a live presence is lost depending on the order of two transfer acks. Needs the pinned checkout, which the tests fetch into `_gla/upstream` |
| `tracker_lossy.exs` | counterexample: the same code with the heartbeat losses chosen by the checker (256 patterns). Passes with two changes to `State.merge/3`, see `docs/STEP9.md` |
| `shard_t1.exs` | counterexample on three unmodified `Phoenix.Tracker.Shard` processes, with a model of Phoenix.PubSub written in Elixir. `docs/STEP10.md` |

The checkout protocol of db_connection (`DBConnection.Ownership.Proxy` and
`DBConnection.Holder`, unmodified) is checked by
`test/step23_db_connection_test.exs`: it passes on the current code and
finds the late deadline timeout that db_connection #355 fixed on the code
before the fix. `docs/STEP14.md`.

Scenario code can call `GlaPlus.Model.choose(options)`; the checker explores
every option.

## Limits

Supported in translated code: pattern matching, guards, maps, closures
(with effects too, also when handed to `Enum` and `:lists` functions), recursion with
effects in any position, `try`/`rescue`/`catch`/`after` around code with
effects, binaries (segments of bytes and of bits, code points, common
`String` functions), calls whose target is a value
(`apply`, a module or function name in a variable), `Enum`, `:lists`,
`:queue` and friends translated from their own source, ETS with match
specifications, and with `shared_ets: true` tables used and handed over
between processes. In the runtime: GenServer with `handle_continue`, idle
timeouts, `terminate/2` and call timeouts (within a budget), gen_statem
(no state enter calls), `receive`, links, exit signals, monitors, timers,
a clock (`clock: true`), the process dictionary.

Processes started during a run (`spawn`, `spawn_link`, `spawn_monitor`,
`GenServer.start_link` with a name or without) take one of a bounded
number of spare processes (`max_spawns`).

Supervisors run from OTP's own `supervisor.erl`: start, restart, giving
up, shutdown, all three strategies and `simple_one_for_one`, children
added and removed while it runs. `DynamicSupervisor`, `Task` and
`Task.Supervisor` run from Elixir's own source (`async`/`await`, `yield`,
`shutdown`, `start_child`, `terminate_child`, `GenServer.stop`), with
process aliases underneath. GenServer and gen_statem processes can be
started during a run and be a supervisor's children.

db_connection's pool is checked under its real supervision tree
(`test/step43_db_tree_test.exs`): a connection process killed while a
client holds the connection is started again and serves the next
checkout, in every interleaving. `docs/STEP31.md`.

`Registry` (also as `{:via, Registry, _}` names), `:pg` and the locks of
`:global` are models written in Elixir over kernel operations
(`lib/gla_plus/models`); `persistent_term`, `counters` and `atomics` are
kernel state. `docs/STEP32.md`.

Since step 33: improper lists (so `:dict`), bit fields and little-endian
or signed integers in binaries, floats as exact fractions (an assumption
every such result states), gen_statem state enter calls, streams
without effects, `sys:get_state/1`. A counterexample can be replayed on
the BEAM also when it starts processes. `docs/STEP33.md`.

Not yet: bitstrings that do not end at a whole byte, `Task.async_stream`
and streams with effects, start and stop with a finite timeout, `sys`
requests other than `get_state` and `terminate`, more than one node.
One delivery model
(enqueue at send time, one node, on-heap queues). Without the scenario option
`clock` time is not modelled: a timer may fire at any moment, a bounded
number of times.

A pass is a pass for the scenario and its bounds, with the assumptions
listed in the result; when a bound cut the exploration short without an
error it says so ("not exhaustive"). The roadmap is section 9 of the HLD,
the latest state `docs/STEP16.md` to `docs/STEP33.md`.
