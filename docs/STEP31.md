# Step 31: a real restart property

Order of work from the HLD, section 17, items 1 to 5.

## Slow suite

`mix test --only slow` on `d768429` (the commit of the review fixes):
13 passed. It had not been run to its end since `56109c6`.

## gen_statem processes started during a run

`:gen_statem.start_link/3,4` and `start/3,4` take a spare process, as
`GenServer.start_link` does: the caller waits for `init/1`; `ignore` and
`{:stop, reason}` come back as `:ignore` and `{:error, reason}`; a name
is registered before `init/1` runs. A supervisor can have gen_statem
children and starts them again. The exit of its parent and a stop
request end a gen_statem as they end a GenServer.

`:gen_server.stop/1,3` and `:gen_statem.stop/1,3` exit with the bare
reason, as `gen:stop/3` does (`GenServer.stop` wraps it);
`:sys.terminate/2,3` sends the request and takes the answer, without
waiting for the process to be gone.

`test/step42_started_statem_test.exs`: 6 cases against the BEAM.

## The rest of the supervisor surface

`Supervisor.start_child/2` (also twice with the same id),
`terminate_child/2`, `restart_child/2`, `delete_child/2` in the states
in which each is refused, `rest_for_one`, and `simple_one_for_one`
through `:supervisor` directly. All from OTP's source, nothing added.
`test/step44_supervisor_surface_test.exs`: 4 cases against the BEAM.

`Task.async_stream` stops as unsupported: a stream is a function, and
enumerating one is not translated.

## Size of the generated module

A function with steps was written out at every call. With shared tables
nearly every library function has steps (a step ends where a table may
have been used), and the module grew with the number of paths to a
function: pieces of `Access.get/3` were there 1,248 times in the
supervision tree scenario below, 12.5 MB, and TLC ran out of memory
reading it.

- **A function with steps whose body is not small is written once**, as
  process code of its own, and called through a return frame, which is
  taken again in the same step. (60 nodes of Core Erlang and more;
  `GLA_SHARED_CODE` sets it, 0 for never.)
- **A step that used no table another process can see goes on.** The
  kernel counted such uses already, to report batches. A step that ends
  only because a table may have been used, and used none and sent
  nothing, now continues in the same step.

| Scenario | Before | After |
|---|---|---|
| db_connection tree, one checkout | 12.5 MB, out of memory | 5.3 MB, 754 states, 21 s |
| shard, three processes (`shard_t1_update`) | 5.8 MB, 122 s | 44 s |
| DynamicSupervisor restart | about 10 s | 3.5 s |

The default suite (510 cases) takes 28 minutes, as before: most of it is
state spaces, not reading modules.

## db_connection under its real supervision tree

`test/step43_db_tree_test.exs`, `test/fixtures/dbtree.ex`. Until now a
stub stood for the pool's supervisor: one process of the scenario waited
to be the connection. Now nothing of the library is replaced:

    boot ─ Supervisor (one_for_all)
            ├─ DynamicSupervisor  DBConnection.ConnectionPool.Supervisor
            │    └─ DBConnection.ConnectionPool.Pool (a Supervisor)
            │         └─ DBConnection.Connection (gen_statem)
            └─ DBConnection.Watcher
    boot ─ DBConnection.ConnectionPool (the pool)

The pool's `init/1` calls `Pool.start_supervised/3`, which asks the
watcher, which asks the DynamicSupervisor to start the pool's supervisor,
which starts the connection with `:gen_statem.start_link/3`. Seven
processes are started during the run. Stubbed: telemetry, the clock
(standing still), unique integers, `Process.info`, process labels, and
the callback module that would talk to a database. `DBConnection.App`
also starts a `Task.Supervisor` and the ownership supervisor, which this
scenario has no use for and leaves out.

| Scenario | BEAM | Model |
|---|---|---|
| the tree starts, one client checks out and in | `{:held, true}` | the same, 754 states |
| a client checks out, kills the connection process, checks in, checks out again | `{{:killed, true, :ok}, {:held, true}, true}` | the same and nothing else, 80,106 states, 5.6 min (slow suite) |

A third one, with two clients (one kills the connection it holds while
the other asks for it), was run once by hand: 788,008 states in 36
minutes, no deadlock, no crash besides the killed process. My time limit
cut the second pass, which collects the outcomes, so what each client
ended with is not recorded and the case is not in a suite.

What the second one says: in every interleaving of the supervisor
starting the connection again, the pool, and the client, the client's
next checkout is served by a connection; nobody is left waiting and
nothing crashes besides the process that was killed.

Two things it shows about the protocol, both the same on the BEAM:

- The holder a client has stays usable to that client after its
  connection process is dead: `Holder.status?/2` is `:ok` and the
  checkin returns `:ok`. The pool learns of the death through the
  connection process itself, not through the holder.
- The supervisor starts a new connection process (another pid), which
  connects and hands the pool a holder of its own.

Timers are held at zero in these scenarios (the pool's idle and queue
timers, the connection's backoff), so the result says "not exhaustive":
behaviours in which one of them fires are not explored.

## Census

Infrastructure applications, 489 entry points in 129 modules: **79% of
entry points, 78 whole modules (60%)**; 76% and 56% before supervisors
and Task. 51 modules are not whole, 31 of them lack exactly one group.
The groups that would finish most modules: ETS operations, Registry /
pg / global, closures, dynamic calls, and more pure `:erlang` BIFs
(3 modules each).

The goal was 80% of the servers, which by whole modules is 104. The
count stands at 78.

## Verification

On `4fbcbbc`: default suite 515 passed (510 in the full run, the 5 cases
of `step44` on their own after it), slow suite 14 passed (63 minutes),
among them the tree scenario with the killed connection and the
1,760,069-state db_connection run.
