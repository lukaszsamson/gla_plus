# Reproduction for phoenix_pubsub: two problems in `Phoenix.Tracker.State.merge/3`

Written against phoenix_pubsub `8ebb24e`. Nothing here needs GLA+ or TLA+.

## Run it

Copy `shard_replay_test.exs` to `test/phoenix/tracker/` in a phoenix_pubsub
checkout and run

    mix test test/phoenix/tracker/shard_replay_test.exs --exclude clustered

Result on `8ebb24e`: 6 tests, 4 failures, under a second. The four failing
tests state the expected behaviour; the two passing ones are controls.

The file starts three real `Phoenix.Tracker.Shard` processes in one VM,
each behind its own `Phoenix.PubSub` with a test adapter that hands
outgoing messages to the test process. The test delivers or drops each
message itself and triggers heartbeats by sending `:heartbeat`, so there
are no sleeps and the outcome does not depend on scheduling. `Shard`,
`State`, `Clock` and `DeltaGeneration` run unmodified. The one difference
from a cluster is in the transport: the shards have different registered
names, so a message for a node is dispatched on that node's topic.

## 1. A live presence is lost for good

Three nodes: owner, peer, observer.

1. The owner tracks `"k"`. The peer receives the heartbeat, the observer
   does not.
2. The owner replaces it (`untrack` then `track`, or `update`). Nobody
   receives that heartbeat.
3. The peer tracks a presence of its own; the owner's and the peer's next
   heartbeats reach the observer.
4. Nothing is lost from here on. The observer asks the owner and the peer
   for a transfer, and both answer.

If the observer handles the **peer's `transfer_ack` before the owner's**,
it never lists `"k"` again: thirty heartbeat periods later all three nodes
have the same clock, so no transfer will be requested, and
`Shard.list/2` on the observer returns only the peer's presence. Its
`handle_diff/2` was never told that `"k"` left. With the two acks handled
in the other order and nothing else changed, every node lists both
presences (the control tests).

Cause: the peer's ack still carries the old tag of `"k"`. `merge/3` accepts
it as a join and inserts it into `values`, whose key `{topic, pid, key}` is
the same for the old and the new tag, so the newer entry is overwritten
while its tag stays in `clouds`. The owner's ack then removes the old tag
and the new one is skipped as already seen.

## 2. A replaced presence is never reported as left

No race is needed.

1. The observer receives the heartbeat in which the owner tracks `"k"`
   with `%{n: 1}`.
2. The owner replaces it; the observer misses that heartbeat.
3. The observer receives the next heartbeat, with `"k"` and `%{n: 3}`.

`Shard.list/2` is right on every node, but the observer's `handle_diff/2`
received two joins of `"k"` and no leave, so an application that folds the
diffs keeps `%{n: 1}` next to `%{n: 3}`. The pid index also gets a second
row for the same presence.

Cause: the same overwrite, in the other direction. The old entry is gone
from `values` when its removal is observed later, so `merge/3` never
returns it among the leaves.

## A change that makes all six tests pass

`merge_both_changes.diff` (apply with `patch -p1`):

- a join older than the entry held for the same `{topic, pid, key}` from
  the same replica is dropped in `accumulate_joins/2`;
- a join that overwrites an entry with another tag also returns that
  entry among the leaves and removes its row from the pid index.

With it, `mix test --exclude clustered` gives 81 passed (the 75 existing
non-clustered tests and these 6). The clustered tests were not run.

Either half alone is not enough: the first alone leaves problem 2, and
filtering only the `:ets.insert` leaves the stale join in the diff.

## Issue draft and a smaller test for problem 2

`ISSUE_DRAFT_replaced_presence.md` is a draft issue for problem 2.
`state_replaced_presence_test.exs` reproduces it at the level of
`Phoenix.Tracker.State` in fifty lines (2 failures on `8ebb24e`, 2 passes
with the diff).

## How it was found and how far it was checked

The first problem was found by the reporter with a model-based test and
on a real cluster. Both were then explored with a model checker (TLC) on
TLA+ generated from the compiled modules:

- three unmodified `Shard` processes running the sequences above, every
  interleaving: the lost presence appears exactly when the peer's ack is
  handled first; with the change there is one final outcome;
- `State` driven by a small harness, with the loss of four heartbeats
  chosen by the checker (256 patterns), every ack order, three nodes
  sampling in turn or at once: upstream has up to five final outcomes,
  including two nodes losing the presence; with the change there is one.

These are bounded checks of specific scenarios (three nodes, four
operations, no node going down), not a proof that the change is correct.

## Oban: `Oban.Peers.Global` after a netsplit heals

`oban/peers_global_heal.exs` (`elixir peers_global_heal.exs`, Oban main
from GitHub or `OBAN_PATH`) and `oban/ISSUE_DRAFT_peers_global_heal.md`.
Two real nodes, a real Oban instance on each, no database. After a
partition both peers lead; once the nodes are connected again the peer
whose election comes first resigns, and if the two elections overlap
both resign and no node holds a lock. Found by
`test/step87_oban_peer_test.exs` on the unmodified module (v2.22.1; the
file is the same on main, 5203d0c).

## Highlander: a globally named child on two nodes

`highlander/two_nodes.exs` (`elixir two_nodes.exs`, Highlander main from
GitHub or `HIGHLANDER_PATH`) and `highlander/ISSUE_DRAFT_two_nodes.md`.
Two real nodes with the README's supervisor on each. With a child that
has a `:global` name and a `terminate/2` of 300 ms: after a partition
heals one node is left without a Highlander (or both, with
`restart: :temporary`), and after the owning Highlander is killed
neither node has a child or a Highlander. Without a name, a killed
owner gives two children at once for as long as the old one takes to
stop. Found by `test/step92_highlander_test.exs` on the unmodified
module (e35ad71).
