# Step 8: the Tracker.update variant, and replicas sampling at once

## Tracker.update

The issue draft names `Tracker.update` twice as the more likely trigger in
practice. In the shard that is `State.leave_join/5`. The harness now takes a
variant (`:retrack` = untrack then track, `:update` = update twice).

| Check | upstream `8ebb24e` | `merge/3` keeps the higher clock |
|---|---|---|
| Sequential script, each ack order: model equals BEAM | yes; peer's ack first loses `"k"` | |
| Scripted losses, ack order left to TLC | counterexample | pass |
| Losses chosen by TLC (256 patterns), replicas sample in turn | counterexample; outcomes: complete, or observer lacks `"k"` | pass, one outcome |

Same results as for untrack + track.

## All three replicas sample at once

Until now each replica's transfers finished before the next one sampled, so
only the two acks to one sampler raced. With `sampling: :together` in
`Fix.TrackerLossyDriver` the three replicas end their sampling window
together and all requests and acks race.

| | distinct states | final outcomes |
|---|---|---|
| upstream | 84,354 | **four**: complete; observer lacks `"k"`; **peer lacks `"k"`**; **both lack it** (clocks equal in all four) |
| patched | 84,120 | one: complete |

About 4.5 minutes per check with 12 TLC workers (two TLC runs each).

The draft says "in some runs a second node drops the presence too"; the
model produces exactly that once sampling is concurrent.

## Confirmation on the BEAM, with real processes

`Fix.Replica` is an ordinary GenServer and `GlaPlus.Model.choose/1` replays
given choices, so the same driver runs on the BEAM.

- Plain runs, all 256 loss patterns, 8 runs each (2,048): **every run
  converges**. The observer asks the owner first and the owner answers
  first, which is the harmless order. Running the code does not find the bug.
- With scheduling perturbed (a helper process keeps suspending a random
  replica for about a millisecond), 1,536 runs: 1,509 complete, 13 with the
  observer lacking `"k"`, 10 with the peer lacking it, 4 with both.
  **Exactly the four outcomes the model lists, and no other.**

The slow test asserts the sound direction only: every outcome seen on the
BEAM is one the model has. Which ones show up depends on timing.

Loss patterns that diverged on the BEAM in that run, besides the one TLC
reported: owner's first heartbeat to the peer only, the next lost, then
several combinations for the last two (peer's heartbeat lost or reaching the
observer; owner's last heartbeat reaching the observer or both).

## Scope

Unchanged from step 7: the harness drives `Phoenix.Tracker.State`, not the
real `Shard`; four fixed presence operations; loss only in the first phase
and only of heartbeats; three replicas; no replica down/up. The pass for the
patched code is evidence within that scope, not a proof of the fix.
