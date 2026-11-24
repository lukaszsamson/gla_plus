# Step 7: letting the model checker choose the heartbeat losses

Step 6 scripted the losses of the finding (T1) and left only the ack order
to TLC. Here TLC also chooses which heartbeats are lost.

## Scenario

`scenarios/tracker_lossy.exs`, unmodified phoenix_pubsub `8ebb24e`, three
replica processes (`Fix.Replica`), driver `Fix.TrackerLossyDriver`:

1. The same four presence operations as in the finding: owner tracks `"k"`,
   owner untracks it, peer tracks `"peer-own"`, owner tracks `"k"` again.
2. Four heartbeats in between. For each, the driver calls
   `GlaPlus.Model.choose([:none, :first, :second, :both])`: it reaches none,
   one or both of the other replicas. 256 loss patterns.
3. Two healthy rounds: every heartbeat reaches everybody, then each replica
   ends a sampling window. Transfer requests and acks are casts between the
   replicas, so the order of two acks to one sampler is a race.

Property (`scenarios/tracker_lossy_props.tla`): replicas ask for transfers
only when clocks differ, so **once all three clocks are equal, every replica
must list both presences**. This does not depend on how many healthy rounds
are enough.

## Results

| Code | Result | Final outcomes over all patterns and orders |
|---|---|---|
| upstream `8ebb24e` | counterexample | two: all three list `["k", "peer-own"]`; or the observer lists only `["peer-own"]`, with equal clocks |
| `merge/3` keeps the higher clock (draft's first fix direction) | **pass** | one: all three list `["k", "peer-own"]`, equal clocks |

Both explorations visit 44,050 distinct states (74,006 / 74,010 generated),
depth 151: about 35 s of model checking with 12 TLC workers, 4.5 min with one.

The schedule TLC reported (it may report a different one on another run):

- owner's heartbeat after the first track reaches only the peer;
- the heartbeat after the untrack is lost;
- the peer's heartbeat is lost;
- owner's heartbeat after the re-track reaches only the observer;
- in the first healthy round the observer asks peer and owner, and handles
  the peer's ack first.

This is a variant of the draft's sequence: there the observer also hears the
peer's heartbeat before sampling.

**Replayed on the BEAM** (`Fix.TrackerLossyReplay`, the same steps applied to
three replica states in one process, real `Phoenix.Tracker.State`): with
those four losses and the peer's ack first, the views are
`{["peer-own"], ["k", "peer-own"], ["k", "peer-own"]}` and all clocks are
equal; with the owner's ack first all three are complete. The slow test also
takes whatever losses TLC picks and requires that some ack order diverges
for good on the BEAM and another converges.

## What the pass for the patched code does and does not show

It shows: for these four operations, any subset delivery of these four
heartbeats, two healthy rounds with the replicas sampling in a fixed order
(observer, peer, owner), and every order of concurrent acks, the patched
code never ends with equal clocks and a missing presence.

It does not show the fix is correct in general. Not explored: other
operation sequences (`Tracker.update`, more keys, more processes), loss
during the healthy rounds, loss or reordering of transfer requests and acks
themselves, replicas sampling concurrently, replica down/up, more than three
replicas. The harness, not the real `Shard`, drives the state.

## What was added

- `GlaPlus.Model.choose/1`: a nondeterministic choice in scenario code. The
  kernel creates one successor per option. On the BEAM it replays choices
  from the process dictionary, so a schedule can be run for real.
- `workers:` in a scenario (TLC worker threads).
- Tests tagged `:slow` are excluded by default: `mix test --include slow`.

Suite: 98 tests in about 150 s by default; 100 with the slow ones, about
5 minutes.
