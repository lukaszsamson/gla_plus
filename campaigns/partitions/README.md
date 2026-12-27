# Routing during a shrink

Run from the root of GLA+ on Elixir 1.20.5 and OTP 28.

```sh
mix gla.check campaigns/partitions/routing.exs --exhaustive
elixir -r campaigns/partitions/routing.ex -e '{true, true, true} = Campaign.Routing.run()'
```

One process shrinks a named `PartitionSupervisor` from two partitions to
one. Another looks up key 1 during the race and again after the resize
returns. During the race either original pid is acceptable. Afterwards
the returned pid must be the live child for partition 0.

The model runs the installed supervisor with two schedulers reported.
Registry setup is stubbed and the registry lock runs its callback directly.
Only one process calls `resize!/2`, so this does not exercise contention
between resizers or prove a pid stays alive after a racing lookup.

## Regrowth and simultaneous resize requests

```sh
mix gla.check campaigns/partitions/grow.exs --exhaustive
mix gla.check campaigns/partitions/compete.exs --exhaustive
elixir campaigns/partitions/beam.exs
mix run campaigns/partitions/unlocked.exs
```

These cases start a single-partition Registry under the name used by
PartitionSupervisor. Both the registry and its lock run from installed
source. Only the scheduler count is stubbed. With a quiet clock, time
advances only when the processes have no step to take. This leaves out
shutdown deadlines expiring while processes are runnable.

After shrinking from two partitions to one, a lookup racing with regrowth
must return either the surviving child or the replacement. The old child
must be dead. The final lookup must agree with the live supervisor child.

In the competing case, two processes request sizes 1 and 2 from a pool
of size 2. The shrink must return 2. If the other request returns 1, the
final size must be 2. If it returns 2, the final size must be 1. Both
cases check the actual child slots and routing. Each scenario requires
both outcomes to be reached. The BEAM script forces each order by holding
one operation, then runs the races without holds.

The negative control bypasses the lock in the competing case. It expects
a crash when the grow sees the new count before the shrink has stopped
the old child and the supervisor refuses to restart a running child.

## Draining and replacing a pool

```sh
mix gla.check campaigns/partitions/drain.exs --exhaustive
mix gla.check campaigns/partitions/replace.exs --exhaustive
elixir campaigns/partitions/beam.exs
```

Draining to zero must stop both workers and make a lookup raise
`ArgumentError`. A request to grow beyond the original maximum must
also raise and leave the count at zero. A different process must still
be able to grow the pool back to two. The racing lookup must observe
either the empty pool or the new worker for key 1. The check requires
both outcomes. The BEAM script forces both and also runs without holds.

The replacement case stops a two-worker pool and starts a one-worker
pool under the same atom name. Child starts return `{:ok, pid, info}`.
Before the first start and between pools the lookup must exit with
`:noproc`. After replacement the route must match the new supervisor's
only child. This case does not cover `{:via, Registry, ...}` names.
The model stops as unsupported when the Erlang supervisor starts a
GenServer with that name.
