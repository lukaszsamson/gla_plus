# Two waiters behind a module's on_load

From the repository root with OTP 28 and Elixir on the path:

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

Observed on OTP 28.5.0.11:

| Callback results | First caller | Older waiter | Newer waiter |
| --- | --- | --- | --- |
| Success | loaded | loaded | loaded |
| Failure, success | on_load_failure | loaded | loaded |
| Three failures | on_load_failure | on_load_failure | on_load_failure |

After a failure the most recent waiter gets the next attempt.
`code_server.erl` prepends requests in `schedule_or_run_loader/4` and
takes the head in `run_loader_next/2`. Success answers all queued
`get_object_code` requests. The queue order and the private state tuple
used by the probe are specific to this implementation.

The second command checks the two entry points separately using the
installed `:code` and `:code_server` modules. It expects two unsupported
operations on this version. The caller stops in `code.erl:573`, where
`:erlang.module_loaded/1` asks about the sample: the model has no load state
and answers only for the modules in it. Server startup now gets past
`:ets.whereis/1` in `code_server.erl:94` and stops at `:erlang.pre_loaded/0`
in line 98. Startup runs only in the generated model. Neither probe reaches
the loading queue.

With stubs, tried once: startup with `pre_loaded/0` stubbed stops at
`:init.fetch_loaded/0` (line 99), with that stubbed too at
`:filename.append/2` (line 106). With `module_loaded/1` stubbed to `false` the
caller goes on to `:persistent_term.get(:code_server)`, which raises as no
server has been started.

## Checking the queue separately

The third command starts with the first caller's callback already in
progress. Two clients race to enqueue their requests before that callback
finishes. For each row above, the check requires both arrival orders,
the same replies as the BEAM probe, the retry order and final module
availability. It also checks that no loader or callback remains pending.
A control requiring FIFO retries must give a counterexample.

The model calls the installed OTP 28 code server's private queue functions
directly. It exercises scheduling, the tagged monitor on a retry, success
notification, failure handling and queue removal. The model driver plays
both the server loop and the first caller. It supplies callback results
and demonitoring on retry, skipping the compilation and installation of
real code. Three stubs supply the object bytes and filename, report the
module as unloaded before a retry and stand in for the VM's code purger.
The final availability check reads the server's modelled ETS table. Only
the separate BEAM probe installs code and calls the loaded module.
