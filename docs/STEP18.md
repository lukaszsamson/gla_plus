# Step 18: db_connection #357 and the real ConnectionPool

Roadmap milestone M3b. The property comes from db_connection commit
`6599057` ("Reject checkouts after deadline (#357)", the fix is in
`Holder.checkout_result`): **a checkout whose deadline has passed does
not get the connection.**

## A clock the scenario moves

Until now time stood still. `Fix.DbClock` is a public table that one
process of the scenario creates; `System.monotonic_time/0,1` is stubbed
to read it, and a client moves it. Reads and writes are uses of a shared
table, so they interleave with everything else.

The scenario forces the situation without comparing times in the model:

- `c1` checks out, moves the clock past `c2`'s deadline, tells `c2` to
  go, and checks in at any moment after that;
- `c2` asks for the connection with that deadline. Whether it is queued
  behind `c1` or arrives after the checkin, its deadline is behind it
  when the connection reaches it.

| Pool | Code | Result | States |
|---|---|---|---|
| `Ownership.Proxy` in front of the fixture pool | `6599057` | pass: `c2` is always refused ("deadline reached while in queue") | 8,402 |
| the same | before #357 | `c2` gets the connection; it is refused only when the deadline timer fires at the proxy first | 2,992 |
| the real `ConnectionPool` | `6599057` | pass: `c2` is always refused | 80,353 |
| the same | before #357 | `c2` gets the connection in some runs | 66,664 |

"Before #357" is `6599057` with the deadline test in
`checkout_result` switched off (`GlaPlus.Upstream.db_connection_before_357_ebin`).
As with #355 this shows that the checker notices the regression on the
current code.

## The real ConnectionPool

`DBConnection.ConnectionPool` runs unmodified, with `Holder`, one
connection, and clients that call the real `Holder.checkout/3`. Also
passing: one client (645 states), two clients with the second in the
pool's queue (9,115). All four runs are exhaustive for their scenario and
bounds.

What it needed beyond steps 16 and 17: `:ets.first/1` (and `last/1`) on
ordered tables. The process dictionary, `terminate/2`, `trap_exit` and
the timer budgets were there.

Stubs, each listed in the assumptions of a run:

| Replaced | By |
|---|---|
| `ConnectionPool.Pool.start_supervised/3`, `stop_supervised/1` (the supervisor of the connections) | a message to `Fix.DbConnProc`, a GenServer of the scenario that stands for `DBConnection.Connection`: it creates the holder with the real `Holder.update/4` and hands it to the pool, and does so again after a disconnect, a stop or a ping |
| `DBConnection.Connection.disconnect/3`, `stop/3`, `ping/2` | a cast to that process |
| `DBConnection.register_as_pool/1` | nothing |
| the clock, `System.convert_time_unit/3` | the scenario's clock; one time unit |
| `System.unique_integer/0` | a counter in the pool's process dictionary |
| `Process.info/2` | `nil` (no stack trace in the error message) |
| telemetry, `Util.inspect_pid/1` | as before |

**The pool's two periodic timers are held at zero**
(`timer_budgets: %{"connection_pool.ex:409" => 0, "connection_pool.ex:415" => 0}`):
the queue poll and the idle ping never fire in these runs. So the CoDel
path that drops slow requests (`drop_slow`, `select/2` with guards) and
the idle ping are not explored; that is the next increment, and it needs
the clock to move by itself.

## Limits of these runs

- One connection, two clients, one deadline timer firing.
- The clock makes one jump, and only a client moves it. A timer still
  fires at any moment, whatever the clock says, so a deadline message can
  arrive "early". For this property that only adds runs in which `c2` is
  refused for a second reason.
- `Fix.DbConnProc` is not `DBConnection.Connection`: connecting cannot
  fail or take time, and there is no backoff.
- No `Ownership.Manager`, no `disconnect_all`, no `max_lifetime`.
