# Step 17: the rest of the GenServer protocol

Roadmap milestone M5. These did not block translation, they were missing
behaviour: a callback that returned one of these forms stopped the run as
unsupported, `terminate/2` was never called, and every call waited
forever.

## What is modelled now

| | Behaviour in the model |
|---|---|
| `{:continue, arg}` in a return of `init/1`, `handle_call/3`, `handle_cast/2`, `handle_info/2`, `handle_continue/2` | `handle_continue(arg, state)` is the next thing the server does, before anything in its mailbox; a reply in the same return is sent first. A module without `handle_continue/2` fails with `undef`, as on the BEAM |
| a timeout in a return (`{:noreply, state, 50}`) | a timer of the server's own that sends `:timeout`; it fires only while the mailbox is empty and is dropped when the server takes a message |
| `:hibernate`, `:infinity` in a return | accepted, no effect |
| `terminate/2` | called when a callback returns `{:stop, ...}` (with the state from that return, after the reply of `{:stop, reason, reply, state}`), and when a callback raises or exits (with the state from before the callback). It runs as process code, so it can send and call. The process ends with the stop reason when it returns, or with its own reason if it fails. Only for modules that define it; the default of `use GenServer` does nothing |
| a value thrown by a callback | taken as the callback's return value, as `gen_server` does |
| `GenServer.call` with a finite timeout (the default 5 s included) | with the bound `max_call_timeouts: n` the call may give up at any moment while it waits, `n` times in a run: the caller exits with `{:timeout, {GenServer, :call, [server, request, timeout]}}` or a `try` around the call catches that. The request stays with the server, which still carries it out; its answer is dropped. Without the bound (0, the default) calls wait, and the result says so |
| exit reasons of failed calls | OTP's form: `{:noproc, {GenServer, :call, [...]}}`, `{reason, {GenServer, :call, [...]}}` when the server dies, `{:calling_self, ...}`. (They were `:noproc` and `{:down, reason}`.) |
| the process dictionary | `Process.put/2`, `get/1,2`, `delete/1` and `:erlang.put/2`, `get/1`, `erase/1`, one dictionary per process |

## Timer budgets by kind

`max_timer_fires` is one budget for every timer of a run. A server that
returns a timeout from every callback, or a pool that starts a periodic
timer in `init/1`, would use it up and mark every pass as cut short.

    timer_budgets: %{idle: 1, "connection_pool.ex:409" => 0}

gives a kind of timer a budget of its own: `:idle` for the timeout a
callback returns, or the end of the place (`file:line`) where the timer
is started. A kind held at 0 never fires, and that is an assumption
listed in the result rather than a limit of the exploration: such a
timer left pending does not make a pass "not exhaustive", and a run that
is stuck with only such timers pending is reported as a deadlock. A place
no timer is started at is an error that lists the places there are.

## Limits a pass can run into

- A call budget that is used up while a call with a timeout still waits:
  the pass is marked not exhaustive, and a run that is stuck there ends
  as inconclusive, not as a deadlock.
- The same for an idle timeout with its budget used up.

## Tests

`test/step28_genserver_rest_test.exs`, 21 cases, the outcomes compared
with the BEAM: `handle_continue` after `init/1`, after a reply, chained,
with a message already waiting, with effects, stopping the server; the
idle timeout firing, restarted by a message, held at zero; `terminate/2`
after a stop by call and by cast, after an error and an exit in a
callback, and failing itself; a thrown return value; a call that can only
end by timing out (a deadlock without the bound), the race of answer and
timeout, the late answer not arriving, the uncaught timeout, the budget
used up; the dictionary in both spellings, per process, and kept between
the callbacks of a server.

## Not modelled

- `terminate/2` when the parent of a process that traps exits sends it an
  exit signal: the model has no parent.
- The reason `terminate/2` and the exit get for an error is the bare
  reason; on the BEAM it is `{reason, stacktrace}`.
- An answer sent twice to the same call: the second one is still
  delivered as a message. Only the answer to a call that timed out is
  dropped.
- `terminate/3` of gen_statem, state enter calls, `repeat_state`.
- A value thrown with a timeout in it does not start the idle timer.
