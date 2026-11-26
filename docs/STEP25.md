# Step 25: a counterexample as a script for the BEAM

`GlaPlus.Replay.script(result, scenario, expect)` writes a standalone
Elixir script from a counterexample. The script starts the scenario's
servers and clients as real processes and lets them run **one at a time,
in the order of the trace**: every process is suspended
(`:erlang.suspend_process/1`) except the one whose turn it is, and a
turn lasts until that process waits in a receive or is gone. At the end
it prints what every client ended with (a value, an exit, or "still
waiting"), compares that with what was expected, and exits with 0 or 1.

    elixir -pa path/to/ebin replay.exs

## The first one

The NimblePool mutant of step 23 (a pool that ignores a client's death).
The model's counterexample is a deadlock after 30 steps; the script has
the turns

    pool c1 pool c1 pool c1 c2 pool c3 pool c3 c4 pool c4

| Build | `c1` | `c2` | `c3` | Script says |
|---|---|---|---|---|
| the mutant | `{:used, :worker}` | killed | **still waiting** | REPRODUCED |
| NimblePool 1.1.0, same schedule | `{:used, :worker}` | killed | `{:used, :worker}` | NOT REPRODUCED |

The same on eight runs out of eight of each.
`test/step34_replay_test.exs` generates the script from the model's
result and runs it against both builds.

## What it is not

- **Coarser than the model.** A turn in the model can end between two
  sends of one process; here it ends when the process waits. A trace
  that needs a cut inside a function is not reproduced, and the script
  reports what it saw instead. (Gates at the model's cut points, put
  into a copy of the code, would close that; not built.)
- **No stubs.** The script runs the real modules, so it is for scenarios
  without stubs. That excludes the db_connection scenarios as they
  stand (clock, telemetry, the connection supervisor); their
  reproductions in `docs/upstream_repro` are written by hand.
- **No timers, no clock.** Timers fire by the real clock. A trace with a
  timer step is replayed without it.
- No gen_statem processes.
- "A process waits" is decided by looking at its status a few times, two
  milliseconds apart: sound enough for these traces, not a proof that it
  has nothing left to do.
