# Connections are started again, and connect again, after their pool has died

<!-- DRAFT for elixir-ecto/db_connection. Not filed. -->

### Environment

* db_connection: master at `6599057` ("Reject checkouts after deadline (#357)")
* Elixir 1.21.0-dev, Erlang/OTP 28
* `pool: DBConnection.ConnectionPool` (the default), `pool_size: 1`

### Summary

When the pool process (`DBConnection.ConnectionPool`) dies, two things
clean up after it, and nothing orders them:

* each connection process finds that there is no pool to give its
  holder to (`Holder.update/5` returns `:error`) and stops with
  `{:shutdown, :no_more_pool}` (`DBConnection.Connection.pool_update/2`);
* `DBConnection.Watcher` gets the pool's `:DOWN` and shuts the pool's
  supervisor down (`:sys.terminate(pool_supervisor, :shutdown, :infinity)`).

If a connection process stops first, its supervisor
(`DBConnection.ConnectionPool.Pool`, `one_for_one`, children
`restart: :permanent` by default) starts it again. The new process calls
the `connect/1` callback, that is, it opens a new connection to the
database, for a pool that no longer exists, and stops the same way when
it tries to hand the connection over. This repeats until the watcher's
call arrives or the supervisor reaches its restart limit and ends with
`:shutdown` on its own.

Nothing is left behind in either case: the tree is gone in the end and
the watcher is alive. What happens in between is the question: up to
`max_restarts` connections per pool slot are opened and dropped after
the pool has died.

### How often

Not often with a watcher that is free to run. With nothing forced, the
script below showed no reconnect in 20 runs out of 20 on an idle machine
(`NO_SUSPEND=1`). What I did see without forcing anything, once in
several runs of a larger test, is the first half only: the connection
process ending with `{:shutdown, :no_more_pool}` instead of the
supervisor's `:shutdown`.

The window is the time the watcher takes to be scheduled, handle the
`:DOWN` and get its `:sys.terminate/3` request handled by the pool's
supervisor. The watcher is one process for all pools of the node, and
its shutdown calls are synchronous with `:infinity`: while it is shutting
down one pool's supervisor (which waits for that pool's connections to
disconnect), the supervisors of other pools that died at the same time
are in exactly this window.

### Reproduction

`reconnects_after_pool_death.exs`, standalone (`elixir
reconnects_after_pool_death.exs`, or `DB_CONNECTION_PATH=. elixir ...`
for a checkout). The watcher is suspended with
`:erlang.suspend_process/1` while the pool is killed, and resumed
afterwards; there are no sleeps in the part that matters. Three runs out
of three:

```
connects before the pool died: 1
connects after the pool died:  3
exit reason of the first connection process: {:shutdown, :no_more_pool}
exit reasons of the later ones: %{{:shutdown, :no_more_pool} => 3}
pool supervisor: ended with :shutdown while the watcher was suspended
watcher alive afterwards: true
children of DBConnection.ConnectionPool.Supervisor afterwards: []
```

Three is the supervisor's default `max_restarts`.

### Expected behaviour

A connection process that stops because its pool is gone is not started
again: there is nothing it could be given to.

### Possible changes

Either would close the window; I have not tested them against the
library's own suite.

* Stop with a reason that the supervisor does not restart: the children
  are `:permanent`, so every reason restarts them. With
  `restart: :transient` for the connection children,
  `{:shutdown, :no_more_pool}` would end the child for good, and a crash
  would still be restarted.
* Or let the connection process check that the pool is alive before it
  connects (`Process.alive?/1` on the pool, or a monitor taken in
  `init/1`), and stop without calling `connect/1`.

### How this was found

By a model of the whole tree (the unmodified `DBConnection.Watcher`,
`ConnectionPool`, `ConnectionPool.Pool`, `Connection` and `Holder`, with
Elixir's `DynamicSupervisor` and OTP's `supervisor`), explored with a
model checker for every order of the processes' steps: the pool is
killed, and the model has two sets of exit reasons for the connection,
`:shutdown` and `{:shutdown, :no_more_pool}`, the second with restarts
in between. The script is the second one on the library itself.
