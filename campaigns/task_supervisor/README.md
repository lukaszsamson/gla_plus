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
