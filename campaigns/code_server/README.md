# Two waiters behind a module's on_load

From the repository root with OTP 28 and Elixir on the path:

```sh
sh campaigns/code_server/beam.sh
MIX_ENV=test mix run campaigns/code_server/check.exs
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
operations on this version. The caller hits `:erlang.module_loaded/1`
in `code.erl:573`. Server startup hits `:ets.whereis/1` in
`code_server.erl:94`. Startup runs only in the generated model.
Neither probe reaches the loading queue, so the concurrent outcomes above
have BEAM evidence only. There are no stubs for the loader or the VM.
