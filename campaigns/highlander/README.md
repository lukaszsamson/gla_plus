# The endings of the three-node Highlander race

Run from the project root with `MIX_ENV=test mix run campaigns/highlander/ends.exs`.
Step 92 uses the same pinned Highlander (`e35ad71`) and fixture. The first
run builds the upstream source. The campaign is separate from the test tiers.

The left owner starts its tree. The right watcher monitors the owner and
tells a third node to disconnect from the left. A lost connection can make
the watcher start a second tree. The ordinary step 92 test checks the law
and the shape of the violating end together. Finding one such end is much
cheaper than listing every possible end.

Here the observation is `Fix.HlProps.alive/1`, one boolean for each process
started, in spawn order, including resolver processes. A disconnected
exchange can leave its resolver alive while a second exchange starts
another. The two trees and those two resolvers need eight spawn slots.
This is a lower bound. An overflow, a budget cut or the 300-second timeout
leaves the set unknown. The campaign exits with status 2 in that case.

## Why the same finite endings remain reachable

`HlNext` only restricts the generated outcome search. Every step satisfies
`Next`. For the reverse inclusion, take any finite execution reaching
`Ended`. The start handshake fixes the first four births as the left
Highlander, its supervisor, its unnamed child and the right Highlander.
Until the fifth birth, the following reorderings suffice.

1. Once a connection has gone, finish outstanding clients in a fixed
   order. The first cut is the third client's disconnect. It has already
   received `:watching`, and the watcher client has received `:go`.
   Every remaining client instruction just returns. Both Highlanders were
   started unlinked. No process monitors these clients, looks up their
   liveness or reads their return values. Moving the returns earlier can
   change exit history, which the observation never reads.
2. Finish the watcher's callback after it has obtained a monitor reference.
   In this fixture the only reference returned to a running `handle_info`
   callback comes from `monitor/1`. Its continuation stores the reference
   and returns `:noreply`. It changes no connection, name, monitor or
   mailbox. A queued DOWN still waits for the callback to finish.
3. Deliver a lone eligible monitor request or disconnect notification.
   The owner cannot die yet. A conflict requires another owner, which
   requires the watcher to handle a DOWN first. The monitor targets a pid,
   so name changes do not affect its target. A cut in the request's
   direction waits for earlier signals (`GnCut`). For the opposite cut,
   `CutLink` generates the same `:noconnection` notification for a pending
   request and an installed monitor, with the same pid and reference.
   The guard excludes connecting links, requests behind a pending cut and
   requests with earlier signals outstanding. A cut DOWN is local and
   survives later cuts. Moving its delivery to the otherwise empty mailbox
   forward leaves the handling order open.
4. Defer the left supervisor's idle hibernation timer. When present it is
   the only timer in this prefix. The scenario has no clock, no other
   message to the supervisor and no competing use of the firing budget.
   Move the firing and any subsequent handling by that supervisor together
   to just after the fifth birth, before running the new process. Neither
   starting the right supervisor nor creating a resolver touches the left
   supervisor. If there is no fifth birth, insert the delayed steps when
   the rest has settled. The timer is allowed there and `Ended` itself
   requires that no timer is due.

Each priority moves a finite local action before unrelated actions or
postpones the sole private timer. It cannot require an infinite sequence
of priority steps before the next original action. After the fifth birth
the relation is exactly `Next`. In particular every resolver, reconnect,
shutdown and child-start race remains open. This argument is specific to
these callbacks and this observation. It does not preserve event order,
intermediate states or liveness and must not be used for those checks.

## Which name-server actions can wait

After the clients return and before the fifth birth, `HlRest` requires
an idle watcher with an empty mailbox, no registration in flight and
no exchange in its resolve phase. The left tree is idle. A monitor signal
can end this interval. We make no assumption about what the watcher will
do after receiving a DOWN. The two actions below can wait one step
under their guards. Recheck the guards after every step.

* **Releasing the exchange locks.** In the unlock phase the to-do list,
  operations and decisions are empty. `GnUnlock` only clears the exchange
  record. `HlHold` rules out another ready exchange, an in_sync for this
  edge and a half-open session that could start a locker. It also excludes
  any pending cut on a link in `GnExLocks`. Such a cut can make the locker
  reconnect. A cut elsewhere cannot generate news or dials from this
  finished exchange. Any change it makes to the exchange record disappears
  on release. A loss report cannot drop an outstanding endpoint because
  there are none. Late updates, reconnects and nodedowns need no release
  and see no unfinished endpoint in either order.
* **Deleting a gone row.** Only `GnDown` for an already marked row can
  wait. `HlKeep` excludes its own pending nodedown, late updates and
  erasure messages. Another cut can only mark the same row gone again.
  Outside the apply phase, a link incident to the row's site must lack a
  fresh direction before deletion can wait. Thus removing the row cannot
  enable reconciliation at that site. During apply, no new exchange can
  start. No application is pending at the site, and the guard checks the
  reverse read too. An endpoint at the pid's home could consult the
  site's row in `GnForgets` when generating an acknowledgement. Keep both
  orders whenever the site occurs in that endpoint's `GnAdds`.

Here is the finite-path argument. At a state, take all the deletions and
the release excluded there. They commute with each other, each can occur
only once without an intervening action, and together they cannot enable
a new reader. In particular the fresh-direction test above also applies
while a release is pending. Removing several rows and releasing together
cannot make a previously blocked exchange ready. None of these actions
changes monitor traffic or the watcher's mailbox. They leave a partition
step, a reconnect or an unfinished apply outstanding, so a path to
`Ended` cannot consist of them alone and the private timer still waits.

In a finite path to an ending, move the first action outside that set to
the front of the path. By the cases above it was already possible and
gives the same state after the postponed steps, apart from the unused
last-step label. This also covers a delivery that wakes the watcher.
Apply the argument to the shorter suffix. Conversely every retained
action is an original transition. This preserves the set of endings,
without requiring the same depths or the same intermediate states.

## Which reconnect states can share a fingerprint

The campaign compares states with `HlView` after the cutter returns. The
ordinary property test still keeps lifecycle events and the original view.
The following arguments concern `Fix.HlProps.alive/1` only.

* **Different histories.** The observation reads the live bits of the
  occupied spare slots in their original order. It reads no events. The
  lifecycle recorder only appends events. Its other effect, refusing node
  stops and restarts, cannot arise here because the only explicit network
  operation is a disconnect. Removing the recorder leaves every process
  step, spawn slot, bound and observation unchanged.
* **Finished sessions.** A quit marker for direction `a → b` can affect
  `GnHalfOpen` only if `b → a` is fresh. Once that reverse direction is
  no longer fresh, the marker cannot become useful again. Only `Connect`
  adds freshness and only for an absent link. The preceding `CutLink`
  removes both quit markers. An existing marker implies a live link,
  since `GnInSync` creates it on a live link and every cut clears it.
  The emptiness shortcut in `GnQuiet` therefore gives the same answer.
  The other reader is an explicit `:global.sync/0`, which these clients
  and Highlander never call. Keep every pending in_sync message. A message
  can outlive a cut even though the quit marker cannot.
* **Packing flag.** After the only client disconnect, no code can enter
  `Disconnect` again. Name-server cuts use `GnCut` instead. The remaining
  reader of `gn_packed`, `GnPack`, can skip an assignment only when both
  sets it would write already have their new values. The flag alone can
  then differ.
* **Repeated monitor references.** Before the fifth birth, the right
  Highlander allocates references only by monitoring the left owner.
  It retries only after consuming the matching DOWN. In the idle state
  selected by `HlWatching`, there is exactly one installed monitor, no
  signal in flight and no queued message at the watcher. The reference
  has never been sent to application code. Its only live occurrences are
  the watcher's private state and that monitor. Rename both to index zero
  and the next index to one in the fingerprint. For two such states, pair
  their current references and pair each following allocation in order.
  No old reference can arrive again. The callback tests only equality,
  so this pairing preserves each subsequent DOWN, retry and start. Other
  processes' reference namespaces are disjoint.

Thus two states with a common key admit matching continuations step by
step, up to private reference renaming and the discarded bookkeeping.
The terminal predicates and the observed vector agree at each matching
end. The queue retains the original states. In particular no pending cut,
name, resolver decision, timer, child or spawn index is coalesced.
