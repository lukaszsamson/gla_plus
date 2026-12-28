# Registration lifetimes

From the repository root on Elixir 1.20.5 / OTP 28:

```sh
mix run campaigns/registry/model.exs
elixir campaigns/registry/beam.exs
```

The first four checks run the installed Registry with one partition, shared ETS and
a quiet clock. Pass `dispatch`, `duplicates`, `reclaim` or `replace` to select a case.

* Dispatch races the owner's unregister. The final lookup is empty in
  both orders. A callback which already has the list can still deliver
  afterwards. The check requires both outcomes and refutes the stronger
  rule that no callback can deliver after removal. Unregister alone is
  insufficient as a delivery barrier.
* Two concurrent registrants hold the same key until lookup and dispatch
  finish. Both reads must include both values exactly once. Batch order
  and the number of callback invocations are immaterial.
* Reclaim a unique key directly through `Registry.register/3` on receipt
  of the dead owner's DOWN. The BEAM run suspends the PID partition
  until the replacement owns the key, then resumes it and checks both
  indexes. The model explores cleanup on either side of registration,
  then uses a quiet-clock tick before checking.
* A server named through `:via` is killed. As soon as its monitor fires,
  start a replacement under the same name. The call must reach the new
  server even if cleanup of the first owner's entries is pending.
  The kernel handles the name registration at GenServer startup as a
  single operation, even with `:source`. This checks racing cleanup and
  routing, without exploring the ETS steps inside that registration.

The BEAM run forces both dispatch orders and runs all cases with one,
two and four partitions. It additionally kills a unique registry's PID
partition, waits for all the partitions to restart and checks that the
surviving owner has lost the old entry and can register anew. The next
checks model two partitions. All these experiments run outside the test
tiers.

## Two partitions

Run from the root of GLA+.

```sh
mix run campaigns/registry/dispatch.exs
mix run campaigns/registry/restart.exs
elixir campaigns/registry/partitions_beam.exs
```

**Handoff during dispatch.** The old subscriber's callback waits for the
old subscriber to unregister, then for a new one to register. The two
registrations never overlap. The final lookup must contain only the new
subscriber. Which callbacks did this one dispatch invoke?

| Old and new PID partitions | Serial | Parallel |
| --- | --- | --- |
| Same | Old only | Old only |
| 1 to 0 | Old then new | Old only, or old then new |
| 0 to 1 | Old only | Old only, or old then new |

The installed Registry visits partition 1 first in serial dispatch.
When it visits 0, the new entry can already be there. Parallel dispatch
starts a task per partition and either task can read first. A control
requires the serial 1 to 0 case to refute the claim that only the old
subscriber gets the event. The two parallel tasks promise no order of what their callbacks send: with
`async_signals: :all`, and on the BEAM, new can arrive before old
(`campaigns/local_order/`). A caller that needs one delivery per logical
subscriber across handoff cannot infer that guarantee from the absence
of overlapping registrations.

Pass `serial` or `parallel` to `dispatch.exs` for one mode. Each model
check requires all the outcomes in its cell and rejects others. The BEAM
script checks each observed result and prints frequencies. A particular
sample may miss the rarer parallel outcome.

**Partition restart.** Both the key and its owner belong to partition 1.
Kill partition 0 and keep the owner alive. A unique Registry restarts both
partitions and the owner must register again. A duplicate Registry restarts
only partition 0 and keeps the entry. The checks inspect the partition pids,
the key lookup and the owner's keys after restart.

**Scope.** The model runs the installed Registry with shared ETS. The only
stub is `:erlang.phash2/2`. It assigns each owner its specified partition
for the whole run and places `:topic` in partition 1 for the unique case.
The BEAM script uses real pids whose hashes give those placements. The
model uses a quiet clock to check the settled state after restart. The
BEAM script waits for both children to be alive and the killed pid to be
absent from the supervisor. Neither checks reads during the restart.

## Mutual exclusion during partition restart

Run from the root of GLA+.

```sh
mix run campaigns/registry/lock.exs
elixir docs/upstream_repro/elixir/registry_lock_restart.exs
```

Two callers use `Registry.lock/3` on the same key. The first sets a marker
inside its callback and removes it before returning. The second looks
for the marker inside its own callback. Neither caller registers a key.
The Registry has one partition and the supervisor stays alive.

The source check uses shared ETS and no stubs. The quiet clock lets the
supervisor restart its child before the second call, then lets the
contender run until it waits or finishes. With no crash the check
requires an exhaustive pass. With the partition killed it requires a
counterexample in which the second callback sees the marker.

The standalone script uses the installed Registry directly. It waits
for the replacement partition, then requires the second call to return
before the first is allowed to leave. In the control it waits for the
second caller to join the queue instead. The crash is injected. This
does not show that an ordinary lock operation can crash a partition.

A second check of each scenario runs a separate ledger
(`campaigns/execution.ex`). Both callbacks announce the start and end of
their work with synchronous calls inside the lock. The ledger survives
the restart and preserves one key per active callback, even when both
use `:key`. The invariant `Laws.exclusive_execution/1` catches the second
entry while the first is still present. This checks only the interval
between ledger operations. They add scheduling points, so the original
marker check also runs on its own without the ledger.

## A dead lock holder and a dead waiter

```sh
mix gla.check campaigns/registry/handoff.exs --exhaustive
elixir campaigns/registry/handoff_beam.exs
```

Two callers wait for a single key. Kill the first waiter and wait for
its monitor notification, then kill the holder inside the callback.
The partition must act on the holder's monitor even though the callback
never sent an unlock. It must skip the dead waiter, grant the lock to
the survivor and serve a fresh call on the same key afterwards.

The partition stays alive throughout. The model runs the installed
Registry with a quiet clock, letting each waiter block before proceeding.
The BEAM script reads the partition's queue and checks the order of the
two pids before injecting the exits.

## A request after the owner has gone

```sh
mix run campaigns/registry/stale.exs
elixir campaigns/registry/beam/stale.exs
```

`Laws.no_stale_routing/2`, with the owners from the registry's tables.

- `kill`, `leave`: the owner of a `:via` name is killed, or unregisters and stays,
  and another process takes the name. No request that begins afterwards goes to
  the first one, also in between. `kept`, the control: a caller that has the pid
  from before asks the first one.
- `subscriber_left`: a dispatch after `unregister` has returned finds nobody.
- `subscriber_killed`: a lookup on duplicate keys that begins after the
  subscriber's `DOWN` and before the partition has cleaned up returns the dead
  process, and the event is lost. The documentation of `Registry` says so
  ("Registrations"); with `confirmed: :replaced` the check passes. On the BEAM
  with the partition held, always; without a hold in 26 of 2,000 dispatches on
  OTP 28 and 21 on OTP 29. With the partition held `lookup/2` on unique keys
  returns the dead owner as well, and `whereis_name/1` nobody.
