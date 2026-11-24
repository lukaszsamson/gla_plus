# Step 9: review fixes, a second Tracker finding, and replay on real Shards

Two reviews of steps 4 to 8 found wrong results in the ETS model and showed
that the candidate fix for the Tracker finding was incomplete. Addressing
them turned up a second problem in `Phoenix.Tracker.State.merge/3`, and
both problems now replay on three real `Phoenix.Tracker.Shard` processes.

## Model fixes

| Finding | Was | Now |
|---|---|---|
| Match-spec guard leaves the integer range | treated as "no match": a wrong PASS | inconclusive, as in ordinary guards |
| `orelse` / `andalso` in a match spec | both operands evaluated, so a failing right operand lost the row | operands left to right, stopping at the one that decides; any number of operands |
| Named table used by another process | crash with `badarg` (a false counterexample) | unsupported, as for unnamed tables |
| Two processes creating a table under the same name | both succeeded | the second fails with `badarg`, as on the BEAM |
| Comparing terms that hold unnamed table ids | stopped as unsupported | ordered by owner and age |
| Survey flagged closures and recursion | undercounted what compiles | no longer flagged |

The kernel now shows each step the names of the other processes' named
tables (`HeapOf`), which is what the two named-table rows needed. Contents
of another process's table are still not visible: `Shard.list/2` reads the
shard's table from the caller, so shared reads remain on the path to
checking the public API in the model.

Not changed yet: an error result still carries no heap (`Err(r)`). That is
correct while an error always ends the process; it must become
`ErrH(r, h)` together with `try`.

Regression tests: `test/step6_ets_test.exs` (five new).

## The harness now records what the application is told

`Fix.Tracker` folds every diff the shard would hand to `handle_diff/2`
(joins added, leaves removed), as a Phoenix.Presence client does, and
exposes the row counts of the two ETS tables. It also drops the delta
history on a full-state transfer, as the shard does (it used to keep it).

Three properties instead of one (`scenarios/tracker_lossy_props.tla`):

- **NoSilentDivergence**: once all clocks are equal, every replica lists
  everything that is tracked.
- **NotificationsMatchState**: the reported joins and leaves add up to what
  the replica lists.
- **PidIndexMatchesValues**: the pid index has one row per value.

## Second finding: a replaced presence is never reported as left

Found by TLC as soon as the second property existed, in unmodified
upstream. No race is involved; one lost heartbeat is enough:

1. The observer hears that the owner tracks `"k"` with `%{n: 1}`.
2. The owner replaces it (`untrack` then `track`, or `update`). The
   observer misses the heartbeat that carries the removal.
3. The observer hears the next heartbeat, which carries `"k"` with
   `%{n: 3}` under a new tag.

`merge/3` inserts the new entry over the old one (same ETS key) and
returns it as a join. The old entry is no longer in the table when its
removal is observed later, so no leave is ever returned for it, and the
pid index (a `duplicate_bag`) gets a second row. The tracker lists the
right thing on every node; an application that folds the diffs keeps
`%{n: 1}` next to `%{n: 3}`.

In the lost-presence case the same mechanism runs the other way: the
observer's application is never told that `"k"` left.

## Candidate changes compared

256 loss patterns, every ack order, two healthy rounds; about 57,000
distinct states and 75 s per check (in-turn sampling).

| Change to `merge/3` | Presence kept | Diffs add up | Pid index | Result |
|---|---|---|---|---|
| none (upstream `8ebb24e`) | no | no | no | counterexample; 4 final outcomes |
| filter only the insert into `values` (my first attempt) | yes | no | no | counterexample |
| drop a join older than the held entry, in `accumulate_joins/2` | yes | no | no | counterexample (the second finding remains) |
| forget the overwritten tag in `clouds` (draft's second direction, literally) | yes | no | no | counterexample |
| treat an overwrite as a leave of the old entry, and forget its tag | yes | yes | yes | pass, one outcome |
| drop the older join AND report an overwrite as a leave | yes | yes | yes | pass, one outcome |

The last two also pass for the `Tracker.update` variant; the last one
passes with all three replicas sampling at once (117,755 states, 4.3 min).
Upstream with concurrent sampling has five final outcomes, including two
replicas losing the presence.

The fifth row reaches the end state by way of a temporary step back (the
application sees `%{n: 1}` rejoin and leave again); the properties look at
final states only, so they do not distinguish it from the last row. The
last row never reports the stale entry at all.

These are passes within this scenario, not proofs of a fix. The patches
are in `test/support/upstream.ex`.

## Replay on real Shards

`test/support/shard_replay.ex` starts three unmodified
`Phoenix.Tracker.Shard` processes in one VM, each behind its own
`Phoenix.PubSub` with an adapter that hands outgoing messages to the test
process. The test delivers or drops each message explicitly; heartbeats
are triggered by sending `:heartbeat`; after each step the shard is asked
for its state, so nothing depends on timing. `test/step11_shard_replay_test.exs`
(14 tests, 0.1 s):

- **Lost presence.** With the peer's `transfer_ack` delivered before the
  owner's, the observer never lists `"k"` again: thirty healthy heartbeat
  periods later all clocks are equal and `Shard.list/2` on the observer
  returns only `"peer-own"`. With the two deliveries swapped and nothing
  else changed, every node lists both. A test asserts that the two
  scripts differ in exactly those two deliveries.
- **Stale notification.** The three steps above; `handle_diff/2` on the
  observer received two joins of `"k"` and no leave.
- Both hold for `untrack`/`track` and for `update`.
- With the last change of the table loaded in place of `State`, all four
  runs end complete and consistent. With only the "older join" change the
  stale notification remains.

Differences from a cluster are confined to the transport: the shards have
different registered names, so a message for a node is dispatched on that
node's topic, and messages pass through the test process.

## What the model did not cover at this point

The model drove `State`, `Clock` and `DeltaGeneration` through a harness;
the real `Shard` was exercised only on the BEAM. Step 10 closes that gap.
