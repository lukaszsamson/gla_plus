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
   past the fifth birth. The timer rule below can delay them further.
   The right supervisor and the resolver both start independently of the
   left supervisor. If there is no fifth birth, insert the delayed steps when
   the rest has settled. The timer is allowed there and `Ended` itself
   requires that no timer is due.

Each priority moves a finite local action before unrelated actions or
postpones the sole private timer. It cannot require an infinite sequence
of priority steps before the next original action. After the fifth birth
`HlStartup` uses `Next` directly. The separate supervisor rules below
continue to apply. This argument is specific to these callbacks and this
observation. It does not preserve event order,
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

## Why the supervisor can do its private work first

The right Highlander runs its registration and lookup in the ordinary
order. After a successful registration it starts an unnamed supervisor,
which starts an unnamed child. A resolver can take a spare slot before
either birth. The order of slots is observable even after a resolver
dies. `HlTree` uses the start waits to identify the two processes,
regardless of their slot numbers.

* **Private steps move earlier.** With the right Highlander waiting in
  start and the kernel permitting process steps (`Calm`), `HlLocal`
  gives priority to the supervisor setting its trap flag, its optional
  private reference allocation, child initialization and the two
  successful start acknowledgements. The reference step is recognized
  from the actual next operation. The child just returns its node and
  the constant delay. These steps allocate no process, use no name or
  connection and make no choice of resolver. Neither the child nor its
  parent can receive an external request during this handshake.
* **A conflict can still arrive.** The resolver targets a Highlander.
  Both trap exits. A conflict at the right one waits in its mailbox
  until start returns. The start acknowledgement is selected by its
  reference, so moving it across such a message leaves that message in
  the same order relative to all other conflicts. Once both births have
  taken slots, at most two of the eight slots can be resolvers, each
  sending at most one EXIT. The watcher consumed its DOWN before it
  registered. Even together with the acknowledgement these messages fit
  in the four-place mailbox. The priority ends before handling a conflict.
* **A birth can wait.** `HlLater` requires the left owner to be quiet,
  no signal or watcher message pending, and no outstanding registration
  or attempt to reach a registrar. It keeps both orders throughout
  resolution and whenever a ready exchange can see different owners.
  Those are the only ways for a resolver to take the next slot. Otherwise
  postpone a successful start and its dependent local work past one
  independent network step. The new processes are local and unnamed,
  their links never cross a cut, and a name server sees the same
  registered Highlander in either order. The network step cannot consume
  the slot. If it enables a competing resolver, the start is available
  immediately afterwards. While the owners are quiet, a cut or a name
  update cannot kill either one. A conflict signal opens the guard before
  its recipient can act on it. The guard also opens at network quiescence.
  Leave the supervisor birth unrestricted if there is no room for both
  it and its child. A failed start at the spawn bound never enters a
  start wait and is never filtered out.
* **Idle timers can wait.** Each supervisor has at most one initial
  hibernation timeout. Its handler hibernates with the same state. The
  two firings fit the budget of two. The single-child shutdown uses a
  receive timeout outside that budget. No application message is
  sent to the supervisor until its owner asks it to stop. While that
  owner is still starting it or is idle with an empty mailbox, move a
  firing and its handling up to the first possible stop, leaving both
  orders open there. If there is no stop, fire once the other work is
  finished. `Ended` still checks for due timers.

For a finite path, take the next private step first when required. Delay
a birth or a timer only across independent work as above, carrying its
local consequences with it. The private initialization has finite length.
The postponed actions cannot supply a missing network step, and the
guards release them before an ending. This gives a path with the same
birth order and live bits. Every retained step still satisfies `Next`.

## Why the tree can shut down before the next network step

This argument depends on the unnamed, non-trapping child, the pinned
Highlander callback and the observation of live slots at `Ended`. It
does not apply to a named child, an arbitrary supervisor or a check of
intermediate states.

1. **Entry.** A Highlander stores `pid` only after its supervisor has
   started the child. The right watcher has consumed its DOWN by then.
   The clients use unlinked starts and send no requests to the trees.
   With a live supervisor, the only thing that can wake this owner is
   a trapped conflict EXIT. It calls `Supervisor.stop` on the local pid
   with an infinite timeout. Even if another conflict arrives, it
   cannot run another callback before returning `{:stop, ...}`.
2. **Private work.** While `Calm`, `HlStop` allows the owner's local
   operations, the supervisor's operations and delivery to its child.
   The pid lookup returns its argument. Only the owner and its tree
   use the stop monitor, acknowledgement, links and child monitor.
   The child neither sends to another tree nor calls a name server.
   Keep the supervisor's timer, the child's exit and the supervisor's
   receive timeout in competition. When a death or link signal needs
   processing, the ordinary `HlTree` choices return.
3. **Moving a step.** Take a finite execution reaching an ending.
   At a priority point, take its next private operation first. The
   skipped network, resolver and other-tree operations cannot enable
   that operation or change its result. A further conflict can cross a
   selective receive because neither the acknowledgement nor the DOWN
   can match it. Its position relative to those two messages is unused.
   The scenario has no clock. The two hibernation timers fit their
   budget in either order, and a receive timeout uses no timer slot.
4. **Capacity.** A conflict needs two different registrations. Even if
   the right tree is still starting, the right registration has already
   taken the success path. It must finish starting both processes before
   the callback can return or handle a queued conflict. Thus on a path
   to an ending with a conflict, the two trees take six slots. No dead
   slot is reused. At most two resolvers can start, each sending at most
   one conflict. After consuming the first conflict, the owner can queue
   one more, an acknowledgement, a link EXIT and a DOWN. These fit the
   four-message bound. Moving private work cannot take a spawn slot or
   force the right tree to start before a resolver.
5. **Exit boundary.** If the moved step enables burial, process the
   local notifications before resuming postponed work when necessary.
   Neither the child nor the supervisor has a remote link, monitor or
   registration. The registered owner is still alive. As soon as its
   supervisor dies, the priority ends. A resolver can still run, a link
   can still break, and either owner can exit first. No step is forced
   across the registered owner's death.

Both trees can be closing. The same argument applies to the left one
first since their private operations use disjoint processes. A shutdown
is finite and an owner in its middle is not quiet. Repeating the move
therefore preserves the order of births and the final live slots.
Conversely `HlStop` filters actual `Next` steps, so it cannot introduce
a new ending.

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
