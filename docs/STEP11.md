# Step 11: links, exit signals, monitors, timers, receive

The survey's largest gap (64% of callbacks) was process lifecycle. The
kernel now models it, and ordinary process code can `receive`.

## Kernel state

One new variable, `sys`:

| Field | Meaning |
|---|---|
| `links` | set of `{p, q}` |
| `mons` | monitors: who watches whom, under which reference |
| `trap` | processes with `trap_exit` set |
| `timers` | pending timers: reference, destination, message |
| `fired` | how many timers have fired |
| `doomed` | processes an exit signal is about to kill |

## What is translated

| Elixir / Erlang | Model |
|---|---|
| `Process.flag(:trap_exit, bool)` | sets the flag, returns the old value; other flags are unsupported |
| `Process.link/1`, `unlink/1` | link to a dead process: `{:EXIT, pid, :noproc}` if trapping, else the caller exits |
| `Process.monitor/1`, `:erlang.monitor(:process, _)` | returns a reference; a dead or unknown target gives `{:DOWN, ref, :process, pid, :noproc}` at once |
| `Process.demonitor/1,2` | with `[:flush]` the DOWN message is removed from the mailbox |
| `Process.exit/2` | `:kill` kills; a trapping target gets a message; `:normal` is ignored otherwise |
| `Process.alive?/1`, `make_ref/0` | |
| `Process.send_after/3`, `:erlang.start_timer/3`, `cancel_timer/1` | see timers below |
| `receive ... after ... end` | see receive below |

When a process dies, linked processes that trap exits get
`{:EXIT, pid, reason}`, the others die with the same reason unless it is
`:normal`, and monitoring processes get `{:DOWN, ...}`.

## Three modelling decisions

**Exit signals take effect when sent.** The kernel already assumes a
message is in the receiver's mailbox the moment it is sent. An exit signal
is treated the same way: after a death, nothing else runs until its EXIT
and DOWN messages are delivered and the processes it kills are dead
(`Settled` guards every other action). This keeps the order "messages the
process sent, then the signal of its death" that the BEAM guarantees per
sender, and adds no interleavings.

**Time is not modelled.** A pending timer may fire at any moment, in any
order, at most `max_timer_fires` times in a run (a scenario bound, default
2). A timer whose destination is dead is dropped. `cancel_timer/1` reports
the full time as the time left. When the budget is used up and a timer is
still pending, a process waiting for it is a limit of the run, not a
deadlock.

**`receive` is a wait, not a loop.** Core Erlang spells a receive out as a
loop over the mailbox with primitive operations. The compiler recognises
that shape and generates two things: a predicate "does some clause accept
this message", from the patterns and guards, and a continuation. The
kernel takes the oldest queued message the predicate accepts and leaves
the others queued (selective receive). With an `after` clause the timeout
can happen whenever no queued message is accepted. A receive sees calls,
casts and replies as the terms they are on the BEAM (`{:"$gen_call", ...}`
and so on).

## Checks

`test/step15_lifecycle_test.exs` and `test/step16_receive_test.exs`: for
each of 21 small cases the model's set of final outcomes is asserted
exactly, and every outcome of 30 to 40 runs on the BEAM must be in it.
Examples:

- a monitor on a process that crashes concurrently: no message yet,
  `{:down, :boom}`, or `{:down, :noproc}` if it was already dead;
- a linked process that does not trap exits dies with the worker, and its
  caller exits;
- start a timer and cancel it: `{true, []}` or `{false, [:tick]}`;
- a selective receive takes `{:want, 1}` and leaves `:noise` for the next
  receive;
- a receive nothing can satisfy is reported as a deadlock, with the line.

The Shard scenario no longer stubs `process_flag`, `link`, `unlink` and
`make_ref`; its results are unchanged.

## Limits

- No process is started during a run (`spawn`, `Task`, supervisors); the
  set of processes is the scenario's.
- A client that returns stays alive in the model, so nothing linked to it
  or monitoring it is told. On the BEAM a finished process exits.
- GenServer's own reaction to its parent's exit, `terminate/2`, call
  timeouts and `receive` inside a closure or recursive function are not
  modelled.
- Exit reasons of a failed `GenServer.call` are simpler than OTP's
  (`{:down, reason}`).
- Cross-sender delays are still not explored: delivery is immediate.
