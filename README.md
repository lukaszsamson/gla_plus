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

Design: `HLD_DRAFT_MERGED.txt`. Results per step: `docs/STEP0.md` …
`docs/STEP12.md`; coverage survey of real projects: `docs/SURVEY.md`.

## Requirements

Elixir 1.21-dev / OTP 28, a JDK 11 or newer (found under Homebrew's
`openjdk@21`, or set `GLA_JAVA`), and `curl` to fetch `tla2tools.jar` on first
use into `_gla/tools`.

    mix test                  # includes TLC runs; about 6 min
    mix test --include slow   # plus the large explorations; about 40 min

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

Scenario code can call `GlaPlus.Model.choose(options)`; the checker explores
every option.

## Limits

GenServer only (no gen_statem, Supervisor, Task, Agent as behaviours).
Supported in translated code: pattern matching, guards, maps, closures,
recursion, a library of `Enum`/`Map`/`MapSet`/`:maps`/`:lists`/`:sets`
functions, and ETS tables private to one process with match specifications.
Not yet: `try`, binaries beyond opaque strings, floats, effects inside
closures or recursive functions, timeouts, monitors, links, crash injection,
shared ETS, persistent_term, process dictionary. One delivery model (enqueue
at send time, one node, on-heap queues). See `docs/STEP8.md` for the latest
state and the HLD for the roadmap.
