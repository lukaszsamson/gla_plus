# Step 6: the Phoenix.Tracker finding, found by the model checker

Target: `~/phoenix_test/verification/T1_ISSUE_DRAFT.md`. A live presence is
dropped by another node after transient heartbeat loss; whether it happens
depends on which of two `transfer_ack` messages the observer handles first.

## Result

`mix gla.check scenarios/tracker_t1.exs`, on the **unmodified**
`Phoenix.Tracker.State`, `Clock` and `DeltaGeneration` of phoenix_pubsub
`8ebb24e`:

```
COUNTEREXAMPLE  ObserverListsLivePresence
   ...
   27 [obs   ] handle_call({:sample, ...}) from driver, casts {:transfer_req, ...} to owner
   28 [obs   ] casts {:transfer_req, ...} to peer
   29 [peer  ] handle_cast({:transfer_req, ...}), casts {:transfer_ack, ...} to obs
   30 [owner ] handle_cast({:transfer_req, ...}), casts {:transfer_ack, ...} to obs
   ...
   41 [obs   ] handle_call(:view) from driver, returns {:reply, ["peer-own"], ...}
   43 [owner ] handle_call(:view) from driver, returns {:reply, ["k"], ...}
terminal observations: ["k", "peer-own"], ["peer-own"]
states: 385 generated, 194 distinct, depth 45        (about 9 s)
```

The scenario scripts the heartbeat loss (the three steps of the draft). It
does not say in which order the acks are handled; TLC explores both and
reports the one where the observer ends without `"k"`. Both terminal
outcomes are listed, matching the draft's "depends on which ack is first".

With the draft's first fix direction applied to a copy of `state.ex`
(in `merge/3`, do not let a join replace an entry for the same
`{topic, pid, key}` from the same replica that has a higher clock), the same
scenario **passes**: the only terminal outcome is `["k", "peer-own"]`.
That shows the change removes this failure in this scenario. It is not a
verification of the fix in general; the second fix direction was not tried.

## How much of this is the real code

- Translated from upstream BEAM files, unmodified: `Phoenix.Tracker.State`
  (689 lines), `Clock`, `DeltaGeneration`, plus Elixir's own `Map`, `MapSet`,
  `Access`, `Keyword`, `List` from their Core Erlang.
- Hand-written harness (`test/fixtures/tracker.ex`): `Fix.Tracker` drives the
  state the way `Phoenix.Tracker.Shard` does (heartbeat, delta generations,
  transfer request/ack), following `tracker_replication_test.exs`;
  `Fix.Replica` wraps it in a GenServer; `Fix.TrackerDriver` is the script.
  **The real `Shard` is not modelled** (it needs timers, monitors, PubSub).
- Checks that the translation is faithful: four sequential scripts over the
  same harness give identical results in the model and on the BEAM,
  including the finding's sequence with each ack order
  (`test/step7_tracker_state_test.exs`).

## What had to be built

1. **A per-process heap** threaded through all compiled code and the kernel.
2. **Private ETS tables** (`set`, `ordered_set`, `bag`, `duplicate_bag`): 14
   operations and a **match-specification interpreter** in TLA+
   (`priv/tla/GlaLib.inc`). Model equals BEAM on 9 fixture functions. A table
   used by a process that does not own it stops the check as unsupported.
3. **An order for strings**, generated like the atom order.
4. `Access` translated from Core; `Enum.with_index/1`, `Enum.reject/2`,
   `:lists.duplicate/2`; Logger calls skipped.
5. Scenarios can read compiled code from explicit directories, so a patched
   build is checked beside the original without being loaded.

## TLC performance: two findings that matter for any generated spec

The first attempt did not finish in five minutes on a script that now takes
1.5 s. The state space was tiny; the time went into TLC's **level analysis**
(`getLevelBound`), which walks into every operator an expression calls and
does not memoise.

- **At run time**, TLC runs it the first time it forces a lazily bound value
  while computing successors. `LET x == Call(...)` is lazy. Compiled code is
  a long chain of such bindings over large operators, so the cost was
  exponential. Fix: bind results by ranging over a singleton set,
  `CHOOSE c \in {body : x \in {Call(...)}} : TRUE`; a variable bound that
  way is an evaluated value.
- **At startup**, TLC runs it on every definition without parameters (`Next`,
  the invariants). Fix: the kernel calls the generated code through an
  operator parameter (`Via5(Step, ...)`), which the analysis does not follow.

Also: a long stretch of pure code is one deeply nested expression, so TLC
runs with a 1 GB thread stack.

## Limits of this result

- Maps and MapSets are enumerated in key order. That matches the BEAM for the
  small tuple-keyed maps here, and the sequential comparison confirms it for
  these runs, but it is an assumption, recorded in the manifest.
- `set` tables are traversed in key order; `select/3` returns one batch.
- Closures and recursive functions cannot send or call.
- Message loss is scripted by the driver, not explored. Exploring loss (which
  heartbeats are dropped) would let the checker find the three-step prefix
  too; that is the natural next experiment.

Whole suite: 94 tests, about 150 s.
