# Poolboy 1.5.2

Run from the root of GLA+. The campaign compiles the original
`poolboy.erl` and `poolboy_sup.erl` with debug information and uses the
same modules on the BEAM and in the model. There are no stubs.

```sh
mkdir -p _gla/poolboy
curl -fsSL https://repo.hex.pm/tarballs/poolboy-1.5.2.tar -o _gla/poolboy.tar
tar -xOf _gla/poolboy.tar contents.tar.gz | tar -xz -C _gla/poolboy
mix run campaigns/poolboy/check.exs
mix run campaigns/poolboy/check.exs handoff stale
```

With a cached Hex package, use
`~/.hex/packages/hexpm/poolboy-1.5.2.tar` in the first `tar` command and
skip the download. With no arguments the script runs all seven cases.
For each one, it runs the clients once on a fresh pool on the BEAM and
checks the return values. It then asks the model for an exhaustive pass
or, for the deliberately broken client, the specific violation.

| Case | What the clients do |
| --- | --- |
| `race` | Two calls to `transaction/3` compete for one worker. Both must finish. |
| `failure` | Throw from a transaction. The caller must be able to borrow again. |
| `owner_death` | A borrower exits without a checkin. The next borrower must get the same worker. |
| `worker_death` | Kill a checked-out worker. A subsequent transaction must get a different pid. |
| `timeout` | Hold the only worker, time out waiting for another checkout, return the worker and borrow it again. |
| `handoff` | A second borrower holds the worker. A nonblocking checkout should find the pool full. |
| `stale` | As in `handoff`, but the first borrower checks in its old pid a second time during the second loan. |

The last case is a misuse control. A checkin carries a worker pid, with
no loan id. Once a later borrower has acquired that pid, the duplicate
checkin can release the later loan. The BEAM run requires overlap and
the model must violate `Laws.exclusive_execution/1`. This does not show
that a well-behaved caller can cause the overlap.

## Scope

One idle GenServer worker, no overflow, one node, a quiet clock and
synchronous local signals. The model starts the pool and ledger as
servers and runs the clients directly. It omits the BEAM driver's
`Task` wrapper and teardown. Only `timeout` permits a call timeout and
the other calls in that case use `:infinity`. There is no claim about
all wall-clock schedules.

The separate ledger in `campaigns/execution.ex` records each use of a
worker between synchronous entry and exit calls. The invariant checks the
list of active pids at every state. The interval excludes the time between
acquiring the worker and entering the ledger and between leaving it and
returning the worker. The ledger adds scheduling points. Passing cases
also require a nonempty ledger to be reachable and an empty ledger at
the end.
