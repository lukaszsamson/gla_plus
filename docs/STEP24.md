# Step 24: the real DBConnection.Connection

In step 18 the connection process next to the real `ConnectionPool` was
a stand-in written for the model. It is the library's own
`DBConnection.Connection` now, a gen_statem with its connect, checkout,
ping, disconnect and reconnect logic, together with `DBConnection.Backoff`.

| Scenario | Result | States |
|---|---|---|
| one client | pass | 789 |
| two clients, the second queued | pass | 10,059 |
| a client disconnects; the connection process disconnects, connects again and hands the pool a new holder; the next client gets it | pass | 13,645 |
| #357: a checkout whose deadline has passed | pass, `c2` always refused | 102,934 |
| the same with the fix switched off | counterexample `NoGrantAfterDeadline` | 34,720 |

The first three are exhaustive for their scenario and bounds.

## How the process is started

The model has no processes that are started during a run, and the
connection needs two things only the running pool has: the pool's pid
and its queue table. `Fix.DbConnStatem` is a few lines around the
library's module: its `init/1` waits for the message that stands for
"the supervisor starts you with these", then calls
`DBConnection.Connection.init/1`; its `handle_event/4` is the
library's.

## What is still replaced

| Replaced | By |
|---|---|
| `ConnectionPool.Pool.start_supervised/3` (a supervisor with one child per connection) | a message to the waiting connection process; no restarts |
| the callback module that talks to a database (`connect/1`, `checkout/1`, `ping/1`, `disconnect/2`) | `Fix.DbConn`: always succeeds |
| the clock | stands still, or the table a client moves (#357) |
| `System.unique_integer/0`, `Process.info/2`, `Util.set_label/1`, `Util.inspect_pid/1`, telemetry, `register_as_pool/1` | constants and a counter |

Gone since step 18: the stubs for `Connection.disconnect/3`, `stop/3` and
`ping/2`, which are casts to the real process now.

## Not explored

- Connect failures and backoff (`Fix.DbConn.connect/1` cannot fail; the
  backoff type is `:exp` so that a disconnect is followed by a reconnect
  and not by the process stopping, which would need the supervisor).
- `after_connect`, connection listeners, `ping` (the idle timer is held
  at zero), `stop`.
- `terminate/3` of a gen_statem is not modelled.

One model change came with it: the identifier of an unnamed ETS table is
a reference (`is_reference/1` is true for it), as on the BEAM.
