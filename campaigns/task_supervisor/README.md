# Cancellation and shutdown under Task.Supervisor

Run `mix run campaigns/task_supervisor/check.exs` from the repository
root. Each case runs on the BEAM and then checks the installed Task and
supervisor code without stubs, with one supervisor and one task. The
model also checks for leftover processes, monitors, timers and messages.

**Cancellation.** In `race` the owner releases the worker and immediately
calls `Task.shutdown(task, :brutal_kill)`. The model must reach both
`nil` and `{:ok, :done}`. The actual BEAM race can give either on one
run. Two controls put shutdown before release (`cancel`) and after the
worker's normal exit (`returned`).

**Caller death.** Kill the caller once the worker has started. A linked
task must die too. An unlinked task must be able to finish work sent
after its caller's death. The supervisor belongs to the observer and
stays alive through both experiments.

**Supervisor shutdown.** A child traps exits and acknowledges cleanup
when it gets the shutdown signal. With an infinite shutdown timeout
the acknowledgement must be present when the supervisor stops.
The `brutal` control kills the child and must violate that requirement.
With `async_signals: :all` the acknowledgement can still be on its way
(`campaigns/local_order/`).
This uses local message delivery and a quiet clock. It does not check
network delivery or a finite shutdown deadline.

## What a task that is given up leaves in the caller

```sh
mix run campaigns/task_supervisor/leaves.exs
elixir campaigns/task_supervisor/beam/late_reply.exs
```

`Laws.resources_released/2` on one operation: `async_nolink`, a look with
timeout 0, and a way to give the task up. The result can come at any moment.

| Case | Left, 1.20.5 | Left, 1.21.0-rc.0 |
|---|---|---|
| `yield` alone (a misuse) | monitor, alias | the same |
| `yield \|\| shutdown`, `:brutal_kill` or `:infinity` | nothing | nothing |
| `yield \|\| ignore`, `yield_many(on_timeout: :ignore)` | the late reply | nothing |
| `await`, `await_many`, the exit caught | the late reply | nothing |
| `yield_many(on_timeout: :kill_task)`, a task that fails | nothing | nothing |

**The late reply.** Before 1.21 these functions leave the receive on the
timeout and then demonitor, which ends the alias. A reply taken in between the
two stays in the mailbox, and the caller was told `nil` or that the time was up.
On the BEAM the caller's time slice has to end there. The script places it, on
one scheduler: 350 late replies in 14,000 tasks ignored and 300 in 14,000 awaits
on 1.20.5 / OTP 28 and on 1.19.7 / OTP 27, none on 1.21.0-rc.0 / OTP 29, whose
source flushes the reply. Without that placing 100,000 runs had none.
`shutdown`, the control, has none anywhere.

**Allowed.** `Task.shutdown/2` starts a process that kills the task if the
caller dies on the way. It is told to go and may still be there when `shutdown`
returns: `allow: [:processes]` in the invariant, and gone in `finally:`.
