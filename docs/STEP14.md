# Step 14: the checkout protocol of db_connection in the model

The second target after Phoenix.Tracker, chosen because it is a different
kind of protocol: ownership of one resource passed between processes,
with deadlines. `DBConnection.Ownership.Proxy` and `DBConnection.Holder`
run **unmodified** from their BEAM files (db_connection `6599057`).

## What the protocol needed

Priced with `GlaPlus.Survey.price` before starting, then built in this
order (roadmap milestone M2):

| Need | What was added |
|---|---|
| `try` around ETS calls (7 sites in Holder) | step 13 |
| `:queue` | step 13 (translated from OTP's own code) |
| Messages built with interpolation and `inspect` | strings as values: construction from literal text and whole binaries, `to_string/1` for strings, atoms and integers, `inspect/1` as a text that is equal for equal terms, `integer_to_binary`, `atom_to_binary`, `binary_to_atom`. Bytes, sizes and matching are still unsupported |
| `&Holder.disconnect/2` | `&Mod.fun/arity` as a closure; the same reference is the same value |
| `node/0,1`, `GenServer.whereis/1` | one node; a pid or the pid behind a registered name |
| `start_timer/4`, `cancel_timer/2` | options accepted; **`async: true` is modelled**: the timer may still fire after `cancel_timer` has returned, or be dropped |
| The connection is an ETS table handed from process to process | shared tables, below |
| Ranges | `Enum` over `first..last//step` |

Also: `{:shutdown, term}` counts as a normal stop in the generic NoCrash
check, as OTP treats it.

## Tables used by more than one process

Scenario option `shared_ets: true`.

- A step sees every table. Each table records its **owner**, its
  **protection** and its **heir**; reading needs the owner or a table that
  is not private, writing needs the owner or a public table, `give_away`
  and `setopts` need the owner. A violation is `badarg`, as on the BEAM.
- **Every use of a table ends the step.** On the BEAM one `:ets` call is
  atomic and two are not, so a read followed by a write must be two steps
  for a race between them to exist in the model. Code that cannot be cut
  (a closure, the protected part of a `try`) keeps its uses in one step;
  that is the remaining approximation, and it is recorded in the
  assumptions of every run.
- `:ets.give_away/3` moves the table and sends
  `{:"ETS-TRANSFER", tab, from, data}`. When an owner dies, a table with a
  living heir goes to it with the same message; other tables are deleted.
  For that a dying process now leaves its heap behind until it is buried,
  and an exit carries the heap of the step it happened in.
- New operations: `lookup_element/3`, `update_element/3`, `give_away/3`,
  `setopts/2` (heir), `info/1,2`.

Without the option nothing changes: tables are used by their owner only,
ETS calls do not end steps, and use by another process stops the check
with a message that names the option.

`test/step22_shared_ets_test.exs` compares with the BEAM: a table given
away, inheritance at the owner's exit, a protected table read but not
written by another process, and a lost update between two writers (the
model finds both final values, 1 and 2).

## The scenario

`test/fixtures/dbconn.ex`, `test/step23_db_connection_test.exs`.

- `proxy`: the real `DBConnection.Ownership.Proxy`.
- `pool`: a pool with one connection, 25 lines written with Holder's own
  pool API (`Holder.new/5`, `Holder.handle_checkout/4`).
- clients that call the real `Holder.checkout/3`, look whether the
  connection is usable while they hold it (`Holder.status?/2`), and check
  in (`Holder.checkin/1`) or disconnect (`Holder.disconnect/2`).

Stubs, each listed in a run's assumptions: the clock (time stands still),
telemetry, `Util.inspect_pid/1`, the proxy's `pruned_stacktrace/1` and
the proxy's queue poll (`start_poll/2`). Until step 15 `Holder.checkout/3`
was replaced by a copy without its redirect branch; it is the real
function now. The redirect itself is not reached in these scenarios (it
needs `Ownership.Manager`).

| Run | Result | States |
|---|---|---|
| one client | pass; holds a usable connection | 284 |
| two clients, the second queued | pass; both hold a usable connection | 3,000 |
| a client with a deadline and one without | pass; the one without never finds its connection closed | 15,543 |
| client disconnects, its deadline arrives late | pass | 1,592 |
| the same on the code before fix #355 | **counterexample**: the proxy exits with `:function_clause` | 1,285 |
| a client dies while it holds the connection | pass; the proxy inherits the table and the pool's log ends `[:checkout, :disconnect]` | 308 |
| the same with a second client | pass; in every end state the pool has its connection back | 2,916 |

Figures as of step 16. The two client-death runs are passes since step
15: the scenario declares the client's exit (`expect_exit`). Between
steps 15 and 16 every pass here was marked not exhaustive, because
`Holder.done/4` uses the table twice inside one `try` and the proxy calls
`Holder.disconnect/2` through a closure, each of which ran as one step.
Since step 16 both are cut into steps (`docs/STEP16.md`) and the passes
are exhaustive for their scenarios and bounds.

### The acceptance test: a bug that was really there

db_connection commit `0c6e67b` ("Ignore stale ownership deadline timeouts
(#355)") added a `handle_info` clause to the proxy. With that clause
removed, the checker finds this in 3 seconds:

1. the client checks out; a deadline timer for the proxy is started;
2. the client disconnects: `cancel_timer(deadline, async: true, info:
   false)`, then the table goes back to the proxy;
3. the proxy drops its holder (`holder: nil`);
4. the cancelled timer fires after all, and no clause of the proxy matches
   `{:timeout, deadline, {ref, holder, pid, len}}`.

On the current code the same scenario passes. Finding it needed three of
the additions above together: ownership transfer, a `try` around it, and
asynchronous cancellation.

## A behaviour the model showed and the BEAM confirmed

With two clients, one of which disconnects while the other is queued at
the proxy, the model reports a deadlock: the queued client waits forever.

The proxy handles the disconnect with
`{:noreply, %{state | holder: nil}}`: it keeps the old client in `client`
and does not look at its queue. A request that arrives afterwards takes
the `%{holder: nil}` clause and gets a new connection; a request already
queued stays queued.

On the BEAM the queue poll (stubbed out in the model) ends the wait.
`docs/upstream_repro/db_connection/queued_checkout_after_disconnect.exs`,
run against `6599057`:

    proxy after c1 disconnected: %{client: c1, holder: nil, queue: [c2]}
    c2: {:error, "... connection not available and request was dropped
                  from queue after 994ms ..."}        (1 s after asking)
    new request after the disconnect: got a connection at once

Whether a queued request should be served with the new connection is for
the maintainers to say; what is established is the behaviour, on the
unmodified library, with a script that shows it.

## A second one: `badarg` in the client when the owner exits

With the owner of the proxy allowed to exit at any moment, one end state
has the client dead with `badarg` (654 states, 6 s, invariant
`NoBadarg`):

1. the proxy gives the holder table to the client;
2. the proxy receives the owner's DOWN, shuts down and deletes the table
   (it is public);
3. the client takes the transfer message and calls
   `:ets.update_element/3` in `Holder.checkout_call/5`, outside any `try`.

`docs/upstream_repro/db_connection/checkout_badarg_when_owner_exits.exs`
forces that order on the library with `:erlang.suspend_process/1`: the
client's `DBConnection.run/2` raises `:badarg` from
`:ets.update_element/3`, three runs out of three. The lookup a few lines
further down is protected by a `try` for exactly this situation; the
update is not.

## One more correction to what a result shows

End states were also reported for the instant between a process dying and
its death being delivered (EXIT and DOWN messages, tables passing to their
heirs). In the client-death scenario that showed a state in which the
pool had not got its connection back, which is not an end state. Terminal
observations and the vacuity probe now look at settled states only.

## Limits of these runs

- One connection, one proxy, at most two clients, one timer firing.
- Time stands still, so "deadline reached before checkout" is not
  explored; a timer fires at any moment instead.
- The queue poll is off. With it on, a queued request can also be
  dropped, which is correct behaviour and more states.
- `DBConnection.Ownership.Manager`, the real `ConnectionPool` and
  `DBConnection.Connection` are not in the scenario; neither is the
  owner of the proxy dying.
