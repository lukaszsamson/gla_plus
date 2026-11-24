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
   (`GenServer.call`, `cast`, `reply`, `send`) ends an action.
3. `priv/tla/GlaKernel.tla` is the hand-written runtime: mailboxes, the
   GenServer loop, call/reply with selective receive, exits.
4. TLC explores every interleaving. The result is a counterexample, a pass,
   `unsupported` (reachable code that cannot be translated) or `inconclusive`
   (a bound was exceeded, or a pass would have been vacuous).

Design: `HLD_DRAFT_MERGED.txt`. Results per step: `docs/STEP0.md` …
`docs/STEP3.md`.

## Requirements

Elixir 1.21-dev / OTP 28, a JDK 11 or newer (found under Homebrew's
`openjdk@21`, or set `GLA_JAVA`), and `curl` to fetch `tla2tools.jar` on first
use into `_gla/tools`.

    mix test            # includes TLC runs; about 45 s

## Scenarios

| Scenario | Expected |
|---|---|
| `two_increments.exs` | counterexample: lost update |
| `two_increments_fixed.exs` | pass |
| `ping_pong.exs` | counterexample: two servers wait for each other |
| `ping_pong_fixed.exs` | pass |
| `relay_race.exs` | counterexample: a call overtakes a relayed cast |
| `busy_cast.exs` | pass |

## Limits

GenServer only. No recursion, closures, `try`, binaries or floats in
translated code. No timeouts, monitors, links, crash injection, ETS,
persistent_term or process dictionary yet. One delivery model (enqueue at
send time, one node, on-heap queues). See the HLD roadmap.
