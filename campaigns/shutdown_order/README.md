# Task cleanup that needs an Agent

Run `mix run campaigns/shutdown_order/model.exs` from the repository root.
Pass `ordered`, `reversed` or `kill` to select a case. Each runs in a
real supervision tree on the BEAM and then under the model.

A task traps exits and acknowledges a job before shutdown begins.
On shutdown it updates a sibling Agent, reads the job back and reports
the result. The supervisor stops children in reverse start order.

* Start the Agent first. The task finishes its read before the Agent stops.
* Start the task supervisor first. The read cannot be reached because
  the update exits with `:noproc`.
* With `:brutal_kill` the task has no opportunity to clean up.

The last two cases must also refute the property that the job was
acknowledged by the store. All cases check cleanup of the tree and its
messages, monitors and timers. The Agent is ephemeral. This exercise
checks shutdown order and acknowledgement, without persistence or a
time bound on a stalled Agent. The model uses a quiet clock.
