# Step 23: NimblePool, a third protocol from another project

After Phoenix.Tracker (replication) and db_connection (ownership of a
connection), a pool from a different code base and author: **NimblePool
1.1.0, unmodified, with no stubs.** Clients go through the public
`NimblePool.checkout!/4`; the worker is a callback module of the
scenario (`Fix.NpWorker`, three callbacks).

| Scenario | Result | States |
|---|---|---|
| one client checks the worker out and in | pass | 30 |
| two clients share the one worker | pass | 384 |
| a client whose function exits while it holds the worker | pass: the pool replaces the worker, the next client gets one | 428 |
| a client is killed at any moment (queued, as the worker is handed to it, holding it, done) while two others use the pool | pass: the others always get the worker, nobody waits forever | 9,753 |
| the same on a pool that ignores a client's death (a mutant) | **counterexample: deadlock**, the worker went to the dead client | 10,343 |

All passes are exhaustive for their scenario and bounds. The same worker
and clients run against a real pool in the test, including the kill.

## What it needed

This is the measure of whether the framework carries over: a handful of
small additions and one bug fix, no new mechanism.

- **A call written out by hand.** NimblePool sends
  `{:"$gen_call", {self(), ref}, request}` itself, with its monitor
  reference as the tag, to avoid a second monitor. A server taking such
  a message handles it as a call; the reply reaches the client's own
  `receive` as `{ref, reply}`.
- `Process.send/3`, `Code.ensure_loaded/1`.
- `apply(worker, fun, args)` three calls deep, with the name written out
  only where the helper is called: a module or name that is a literal at
  the call narrows the choice (before: every exported function of every
  module, over the limit).
- A `case` whose branches yield two values at once (`<A, B>` in Core
  Erlang).
- **A compiler bug found by it**: the variables of a pinned map key
  (`%{^ref => ...}`) were attributed to the wrong clause when the clause
  body compiled patterns of its own, leaving a variable unbound in the
  generated code. It showed as a TLA+ error, not as a wrong result.

## Not in these runs

- Checkout with a timeout (`deadline/1` reads the clock; it needs
  `clock: true`).
- Lazy pools, `worker_idle_timeout` and pings, `handle_update`,
  `handle_info` for workers, asynchronous worker initialisation
  (`Task.Supervisor.async`, the one thing of NimblePool the compiler
  does not translate).
- More than one worker.
