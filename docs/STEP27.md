# Step 27: processes started during a run

Roadmap milestone M7, first part. Until now every process of a run was
named in the scenario and existed from the start.

## Spare processes

A scenario whose code starts processes gets spare processes
(`spawned1`, `spawned2`, ...; the bound `max_spawns`, default 3). They
are not there at the start. A start takes the first one that is left, and
a process that has ended is never used again, so a pid names one process
for the whole run. A start with no spare left ends the check as
inconclusive. A program that starts nothing has no spares, and its state
space is what it was.

Taking the first spare makes the pid depend on the order of the starts:
two processes that each start one give two states where the BEAM has
"the same" state with other pids. That costs states, not correctness.

## What is translated

| | In the model |
|---|---|
| `spawn/1`, `spawn_link/1`, `spawn_monitor/1` | the new process is there when the call returns and takes its first step at any later moment; the link or the monitor is set in the same step, as on the BEAM |
| `spawn/3`, `spawn_link/3`, `spawn_monitor/3`, `:proc_lib.spawn/1,3`, `:proc_lib.spawn_link/1,3` | as `spawn(fn -> apply(m, f, args) end)` |

A started process is a process like the scenario's own: it can send,
receive, call servers, start processes, be linked, monitored and killed.
When its function returns it ends with `normal`.

A started process that ends with another reason is a crash like any
other (`NoCrash`); the scenario names the ones it expects:
`expect_exit: [spawned1: :boom]`.

## GenServers started during the run

`GenServer.start_link/2,3`, `GenServer.start/2,3`,
`:gen_server.start_link/3,4` and `:gen_server.start/3,4` take a spare
process too. The module is a value of the call; the callbacks of every
module the program starts this way are compiled (when one call does not
name its module, those of every GenServer module of the scenario).

| | In the model, the same on the BEAM |
|---|---|
| the call returns | when `init/1` has returned: `{:ok, pid}`, and what `init/1` sent is already there; with `{:continue, _}` before `handle_continue/2` runs |
| `init/1` returns `{:stop, reason}` | `{:error, reason}`, the process ends with `reason`; a linked caller that does not trap exits ends with it too |
| `init/1` returns `:ignore` | `:ignore`, the process ends with `normal` |
| `init/1` raises or exits | `{:error, reason}` |
| a linked caller that traps exits | gets no `{:EXIT, pid, reason}` message for a start that failed (`proc_lib:start_link` takes it), and gets one when the server dies later |
| `name: atom`, `{:local, atom}` | the name is there while `init/1` runs; a second start under a name that is taken gives `{:error, {:already_started, pid}}`; the name is free again when the process is dead |

The started server is a GenServer like the scenario's own: calls, casts,
`handle_continue/2`, idle timeouts, `terminate/2`, stops.

## Names

`Process.register/2`, `Process.unregister/1` (and `:erlang`'s) give and
take names during the run, with the BEAM's failures (`badarg` for a name
that is taken, a process that has one, a process that is dead).
`whereis`, calls and sends by name see them. A name of the scenario
(`registered:`) can not be unregistered.

## Not modelled

- An error nobody catches ends the process with the bare reason; on the
  BEAM it is `{reason, stacktrace}`.
- `:proc_lib` sets `$ancestors` and `$initial_call` and writes a crash
  report; none of that is there.
- `spawn_opt`, `Process.spawn/2` with options, `spawn` on another node.
- A start with a timeout that passes, with `:via` or `:global` names,
  with other options (`spawn_opt`, `hibernate_after`, `debug`): the
  check stops as unsupported, except `timeout:`, which is ignored.
- A failed `init/1` gives `{:error, reason}` with the bare reason.
- `Registry`: next. (Supervisors: step 28; `DynamicSupervisor` and `Task`: step 29.)

## Tests

`test/step36_spawn_test.exs` (16 cases), outcomes compared with the BEAM:
a closure and an MFA; `proc_lib`; a linked process that fails, with and
without `trap_exit`; a monitor, with a normal end and with an error; two
started processes whose messages arrive in either order; a worker per
item; a started process that calls a server; a server that hands a call
to a process it starts, which answers with `GenServer.reply/2`; a
process that starts one itself; the starter of a linked process dying;
more starts than spares.

`test/step37_start_test.exs` (22 cases), compared with the BEAM: a
started server used with calls; unlinked; Erlang's spelling; a message
from `init/1`; `{:continue, _}`; `{:stop, _}` with a normal and another
reason, linked and not, trapping and not; `:ignore`; an `init/1` that
raises; a stop seen by a monitor; a crash seen by the linked starter;
`terminate/2`; two servers of one module; a server that starts a worker
per key, with two clients; names in all the ways above.

## Census

Infrastructure applications (489 entry points in 129 modules): **76% of
entry points, 56% of whole modules** (75% and 53% before). 57 modules
are not whole; 31 lack exactly one group. The census counts a call as
translated when its function is; a `start_link` with options the kernel
does not model still stops a run.
