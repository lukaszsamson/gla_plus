# Verification campaigns

Each directory here checks the code of one library or one part of OTP or
Elixir with GLA+, and mostly repeats what it finds on the BEAM. The campaigns
are run by choice. They are not part of the test suite, of `scripts/check.sh`
or of the version matrix, and no push or release waits for them. Some need
another project's sources, and some take hours.

The table is a summary. Each campaign's README says what was checked, under
which assumptions and bounds, what did not finish, and how to read the
results. A result is what was seen with the versions named there.

Commands are run from the root of GLA+. "Installed" means the module of the
Elixir or OTP release that runs the check.

| Campaign | Target and version | What was checked | Findings | How to run |
|---|---|---|---|---|
| [broadway](broadway/README.md) | Broadway 1.3.1 | Batching, acknowledgements, worker death during shutdown | Claims that are too strong fail as expected (a drop without a receipt, two effects with one receipt); these concern the client's delivery policy | `MIX_ENV=test mix run campaigns/broadway/check.exs /path/to/broadway`, then `failures.exs` |
| [code_server](code_server/README.md) | OTP 27, 28, 29 | Queue behind `on_load`, caller and callback death, arrivals during a failing retry | A late caller can overtake an older waiter. The model checks the queue and only the BEAM loads code | `sh campaigns/code_server/beam.sh`, `MIX_ENV=test mix run campaigns/code_server/queue.exs` |
| [deadlines](deadlines/README.md) | `GenServer.multi_call`, `:erpc` (installed) | A deadline that expires with work still running | A timed-out call can still have committed; a blind retry executes twice | `mix run campaigns/deadlines/model.exs` |
| [dynamic_supervisor](dynamic_supervisor/README.md) | Elixir `DynamicSupervisor` 1.19.7, 1.20.5, 1.21.0-rc.0 | Starts against stops, `max_children`, restarts, `terminate_child` | 1.21.0-rc.0: a stop can hang for ever; 1.19 and 1.20: a supervisor killed while it stops can leave a child behind | `sh campaigns/dynamic_supervisor/run.sh 28` |
| [ex_unit](ex_unit/README.md) | ExUnit runner and server, Elixir 1.20.5 | Admission, batching, groups, failure limits, interruption, repeat | On 1.20.5 a repeated suite runs modules and parameters in reverse order; 1.21.0-rc.0 passes | `mix gla.check campaigns/ex_unit/batch.exs --exhaustive` |
| [finch](finch/README.md) | Finch 0.21.0, NimblePool 1.2.0 | One HTTP/1 slot, cancellation and waiter death racing with a checkin | The next checkout succeeds, metrics recover and the pool no longer tracks the dead waiter | `MIX_ENV=test mix run campaigns/finch/check.exs`, `MIX_ENV=test mix run campaigns/finch/beam.exs` |
| [gen_event](gen_event/README.md) | `:gen_event` (installed, OTP 28) | A supervised handler swapped beside an event | If the old handler removed itself first, the swap returns `:ok` and no exit notification follows on deletion | `MIX_ENV=test mix run campaigns/gen_event/check.exs` |
| [gen_stage](gen_stage/README.md) | GenStage 1.3.2 | Cancellation with one outstanding demand | With `async_signals: :all` a job emitted after the cancel call returned can still be delivered | `MIX_ENV=test mix run campaigns/gen_stage/check.exs` |
| [gen_stage/recovery](gen_stage/recovery/README.md) | GenStage 1.3.2 | A replacement consumer asking while a job is buffered | The consumer receives job 2 before job 1 | `MIX_ENV=test mix run campaigns/gen_stage/recovery/check.exs`, `beam.exs` |
| [gen_stage/delivery](gen_stage/delivery/README.md) | GenStage 1.3.2 | Job identities across a consumer swap | No job lost or repeated; the two controls fail as expected | `MIX_ENV=test mix run campaigns/gen_stage/delivery/check.exs` |
| [gen_statem](gen_statem/README.md) | OTP `gen_statem`, OTP 28 and 29 | GLA+'s written model against the BEAM, and OTP against its documentation | No run of the BEAM that the model lacks is known; `{:timeout, :update, content}` never updates; other documentation surprises | `sh campaigns/gen_statem/run.sh 28` |
| [highlander](highlander/README.md) | Highlander at e35ad71 | Enumerate process survival after a third node disconnects | The complete set is still unknown | `MIX_ENV=test mix run campaigns/highlander/ends.exs` |
| [horde](horde/README.md) | Horde 0.10.0 and `main`, two nodes | `Horde.Registry` and `Horde.DynamicSupervisor` under cuts and node stops | After a cut, more copies start and some cannot be terminated; on `main` a named child is not started again; `start_child/2` can wait for ever; and others | `sh campaigns/horde/run.sh 28` |
| [local_order](local_order/README.md) | The other source-based campaigns, OTP 28 and 29 | The same scenarios with messages of two senders in either order | `Task.async_stream` can lose a value or crash the caller; no order between partitions in parallel `Registry.dispatch` | `sh campaigns/local_order/run.sh 28 supervisor` |
| [logger_olp](logger_olp/README.md) | OTP `logger_olp`, OTP 27, 28, 29 | Flush of a queued request, the burst window | A caller that abandoned a request can get a stray reply after a flush; one event over the burst limit after a window expires | `MIX_ENV=test mix run campaigns/logger_olp/check.exs` |
| [nimble_pool](nimble_pool/README.md) | NimblePool 1.2.0 | Checkout after a skipped request | A queued borrower is left waiting beside an idle worker; a queued command loses its wrapper; monitors are left after rejections | `MIX_ENV=test mix run campaigns/nimble_pool/check.exs` |
| [parallel_compiler](parallel_compiler/README.md) | `Kernel.ParallelCompiler`, `Module.ParallelChecker`, Elixir 1.20.5 | Waits for later definitions, verification, loading | A module whose `on_load` fails can release a waiter as if it were loaded | `mix run campaigns/parallel_compiler/model.exs` |
| [partitions](partitions/README.md) | `PartitionSupervisor`, Elixir 1.20.5 | Shrink, regrowth, competing resizes, replacement | `whereis_name/1` can give the dead pid of a killed child until its row is replaced | `mix gla.check campaigns/partitions/routing.exs --exhaustive` |
| [poolboy](poolboy/README.md) | Poolboy 1.5.2 | Checkout, timeouts, owner and worker death, overflow | The cases pass; a duplicate checkin by a misbehaving client releases a later loan | `mix run campaigns/poolboy/check.exs` (sources under `_gla/poolboy`) |
| [poolboy/waiters](poolboy/waiters/README.md) | Poolboy `master` at 9212a87 | Waiters that leave during overflow | All forced orders recovered | `MIX_ENV=test mix run campaigns/poolboy/waiters/check.exs /path/to/poolboy` |
| [poolboy/replacement](poolboy/replacement/README.md) | Poolboy `master` at 9212a87 | A worker that fails while a borrower waits | A waiter can be granted an already dead pid; capacity recovers | `elixir campaigns/poolboy/replacement/beam.exs` (with `POOLBOY_SRC`) |
| [pubsub](pubsub/README.md) | Phoenix.PubSub 2.4.1, one node | Local delivery, unsubscribe races, subscriber death | An unsubscribe does not stop a delivery already in flight | `MIX_ENV=test mix run campaigns/pubsub/check.exs /path/to/phoenix_pubsub` |
| [ranch](ranch/README.md) | Ranch 2.2.0 and 2.4.0, OTP 28 | Admission after a connection exits or is removed | Capacity is recovered; an explicit removal is not a termination, by design | `elixir campaigns/ranch/loopback.exs /path/to/ranch` |
| [registry](registry/README.md) | Elixir `Registry` 1.20.5 | Registration lifetimes, dispatch across partitions, restarts, `lock/3` | Dispatch can still deliver after unregister; with an injected partition crash `lock/3` loses mutual exclusion | `mix run campaigns/registry/model.exs` |
| [requests](requests/README.md) | `gen_server` request collections (installed) | Waiting, abandoning and checking replies | Waiting with a timeout does not abandon the request (documented) | `mix run campaigns/requests/check.exs` |
| [shutdown_order](shutdown_order/README.md) | A supervision tree with a task and an Agent | Cleanup at shutdown | Children started in the wrong order, or `:brutal_kill`, lose the cleanup | `mix run campaigns/shutdown_order/model.exs` |
| [stdlib_spike](stdlib_spike/) | `Task.async_stream` and `Kernel.ParallelCompiler` from source | A spike on running library source; its stand-ins are used by `parallel_compiler` | No README | `sh campaigns/stdlib_spike/run.sh SCENARIO.exs` |
| [supervisor](supervisor/README.md) | OTP `supervisor`, OTP 28 and 29 | Restart intensity, shutdown, strategies, child operations | Under `one_for_all` and `rest_for_one`, siblings waiting for a restart can be left down for good by `terminate_child/2`, and others of the same cause | `sh campaigns/supervisor/run.sh 28` |
| [task_stream](task_stream/README.md) | Elixir `Task.async_stream` 1.19.7, 1.20.5, 1.21.0-rc.0 | Ordering, concurrency, timeouts, early stops, owner and helper death | A full `Task.Supervisor` can hang the caller for ever; after a caught timeout the stream is not closed; and others | `sh campaigns/task_stream/run.sh 28 6` |
| [task_supervisor](task_supervisor/README.md) | `Task.Supervisor` (installed) | Cancellation, caller death, supervisor shutdown | On 1.19 and 1.20 `await` or `ignore` can leave a late reply in the mailbox | `mix run campaigns/task_supervisor/check.exs` |
| [thousand_island/admission](thousand_island/admission/README.md) | Thousand Island at e92101b (BEAM only) | Handler admission with one slot | A handler's `{:stop, :max_children}` cannot be told from a full listener | see its README |
| [thousand_island/handoff](thousand_island/handoff/README.md) | Thousand Island at e92101b (BEAM only) | Suspend during connection setup | An idle handler keeps the only slot and new clients are rejected | see its README |

Files used by more than one campaign: `execution.ex` (a ledger of who is inside
a protected section, for `registry` and `poolboy`), `signals.ex` (the runner of
the script campaigns) and `signals_view.ex` (what `local_order` compares).
