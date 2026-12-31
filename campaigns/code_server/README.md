# Callers waiting for a module's on_load

From the repository root with Elixir and OTP on the path. The queue
campaign also needs the running OTP's `kernel/src/code_server.erl`.

```sh
sh campaigns/code_server/beam.sh
MIX_ENV=test mix run campaigns/code_server/check.exs
MIX_ENV=test mix run campaigns/code_server/queue.exs
```

The first command compiles a disposable Erlang module into a temporary
directory and launches a fresh VM for each case. The first caller runs
`:code.ensure_loaded/1` and the sample's `on_load` waits for a message.
Two more callers ask for the same module. Before releasing the callback,
the script checks the actual code server's queue with `:sys.get_status/1`.
It also checks which caller owns each retry, the final module availability
and that no pending work for the sample remains.

Observed on OTP 27.3.4.21, 28.5.0.11 and 29.2.1.

| Callback results | First caller | Older waiter | Newer waiter |
| --- | --- | --- | --- |
| Success | loaded | loaded | loaded |
| Failure, success | on_load_failure | loaded | loaded |
| Three failures | on_load_failure | on_load_failure | on_load_failure |
| Newer waiter killed, failure, success | on_load_failure | loaded | killed |
| Callback worker killed, success | on_load_failure | loaded | loaded |

In two more cases the first caller and the newer waiter both see
`on_load_failure`. A third waiter races with the second failure. Both
it and the older waiter see the module loaded. Which caller performs
the successful retry depends on the order.

* **During the retry**, the late request enters the queue while the
  second callback is blocked. The late caller performs the third load.
* **After the retry fails**, the older waiter has already started the
  third load when the late request arrives. The older waiter finishes it.

After a failure the most recent waiter gets the next attempt.
`code_server.erl` prepends requests in `schedule_or_run_loader/4` and
takes the head in `run_loader_next/2`. Success answers all queued
`get_object_code` requests. The queue order and the private state tuple
used by the probe are specific to this implementation.

A dead queued caller stays in the queue until its turn. The code server
then monitors the dead pid and the tagged `LOADER_DOWN` advances the
queue. The worker running the hook already has a tagged monitor.
Its `ON_LOAD_DOWN` with reason `killed` is handled as a failed callback.
The check of interest is that every surviving caller gets a
result once the finite queue drains. These cases make no claim about
starvation when new requests and failures continue indefinitely.

The second command checks the two entry points separately using the
installed `:code` and `:code_server` modules. It expects two unsupported
operations. The caller stops in `code.erl` at `:erlang.module_loaded/1`.
The model has no load state and answers only for the modules in it.
Server startup gets past `:ets.whereis/1` in `code_server.erl` and stops
at `:erlang.pre_loaded/0`. Startup runs only in the generated model.
Neither probe reaches the loading queue.

In an earlier OTP 28 run, stubbing `pre_loaded/0` led to
`:init.fetch_loaded/0` (line 99), with that stubbed too at
`:filename.append/2` (line 106). With `module_loaded/1` stubbed to `false` the
caller goes on to `:persistent_term.get(:code_server)`, which raises as no
server has been started.

## Checking the queue separately

The third command checks six scenarios. The first two waiters race to
enqueue behind an active callback. The arrival scenario also races the
third request with the second failure, covering the two orders held
separately in fresh VMs. The check requires the entire set of replies
and retry owners for both initial arrival orders, the final module
availability, empty queues and empty mailboxes for surviving callers.
`Laws.waiters_released/2` checks the clients that joined the queue.
A reply can report a failed load. Only a confirmed `:killed` exit is
counted as a death. This final check of a finite workload assumes no
FIFO order and says nothing about a stream of retries that never ends.
The FIFO controls must produce counterexamples both for the first retry
and when the late caller overtakes the oldest waiter.

The campaign builds a copy of the running release's `code_server.erl`
under `_gla/code_server`. It changes only the module name (including the
reply tag `?MODULE`) and exports five private queue functions. The old
direct calls to private functions of `:code_server` fail with `:undef`.
The actual VM's code server stays untouched.

The driver represents the server loop and the first caller. It handles
the tagged monitor messages for both kinds of death. In the worker
death case OTP's `schedule_on_load/4` spawns the monitored worker,
with the VM callback replaced by a function that waits. Other cases
start from a pending callback. The driver supplies retry results and
demonitors the retry caller as the server does on `load_ok`. Three
other stubs supply the object bytes and filename, report the module as
unloaded before a retry and stand in for the VM's code purger. The
availability check reads the modelled ETS table. Only the BEAM probe
installs code and calls the loaded module.
