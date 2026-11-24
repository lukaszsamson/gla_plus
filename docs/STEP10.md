# Step 10: stubs, loops with effects, callback modules, and the real Shard in the model

The goal set for an MVP: check the unmodified `Phoenix.Tracker.Shard`, not
a harness around its data structure. Three compiler features were missing;
with them the shard compiles from its BEAM file and TLC finds the lost
presence on three real shards.

## Stubs written in Elixir

A scenario replaces functions the model cannot or should not run:

```elixir
stubs: %{
  {Phoenix.PubSub, :broadcast_from!, 4} => {Fix.ShardStubs, :broadcast_from!},
  {Phoenix.Tracker.Shard, :random_ref, 0} => {Fix.ShardStubs, :random_ref}
}
```

The stub has the same arity and is compiled like any other code of the
scenario, so it can send, call, and use `GlaPlus.Model.choose/1`. Private
functions can be replaced too. Every replacement is recorded among the
result's assumptions and in `manifest.json`. `test/step12_stubs_test.exs`.

## Loops whose body has an effect

A closure used to be an operator without effects, so
`Enum.each(peers, fn p -> send(p, msg) end)` was unsupported. That is how
a broadcast is written, and how the shard asks each replica for a
transfer. When the closure is written at the call (directly, or as Elixir
compiles it, through `let`) and its body or a function it calls has an
effect, the loop is now compiled in place: a segment holding the remaining
elements and the accumulator, whose body is ordinary process code and
re-enters the segment from its continuation. Each element is its own
step; no kernel change was needed.

Covered: `Enum.each/2`, `Enum.reduce/3`, `Enum.map/2`, `:lists.foreach/2`,
`:lists.foldl/3`, `:lists.map/2`, list comprehensions, nesting, effects
reached through called functions, choices. Not covered: a closure passed
in from elsewhere, other `Enum` functions, and recursive functions with
effects (still reported as unsupported). `test/step13_effect_loops_test.exs`
compares four cases with the BEAM and checks that a lossy broadcast to two
peers has exactly four outcomes.

## Calls through a module held in a variable

`state.tracker.handle_diff(diff, tracker_state)` is how a behaviour calls
its callback module. Such a call becomes a choice, on the variable's
value, among the scenario's modules that define that function.

## Smaller additions

`:lists.keyfind/3`, `keymember/3`, `keydelete/3` (what `Keyword` uses),
`is_binary/1`, `is_bitstring/1`, `is_number/1`, `is_reference/1`. Two
compiler bugs found on the way: an unsupported guard inside a closure
escaped as an exception, and a pinned map key holding a literal produced
an invalid parameter name.

## The real Shard in the model

`scenarios/shard_t1.exs`, `test/fixtures/shard_model.ex`:

- **Unmodified, from BEAM files:** `Phoenix.Tracker.Shard`, `State`,
  `Clock`, `DeltaGeneration`, `Replica` at `8ebb24e`.
- **Phoenix.PubSub:** `Fix.Net`, a GenServer of 20 lines that knows who is
  subscribed and forwards broadcasts and direct messages. Five PubSub
  functions are stubbed to talk to it.
- **Timers:** `send_after` is a stub that does nothing; the driver sends
  `:heartbeat` to a shard to start a period.
- **Links and exits:** `process_flag`, `link`, `unlink` are stubs; no
  process dies in these scenarios.
- **Generated values:** `make_ref`, `random_ref`, the replica version and
  the clock are constants. The shard never compares them here.
- **Application:** `Fix.ShardTracker`, whose `handle_diff/2` folds the
  diffs.
- **Driver:** the issue draft's sequence, using the shard's own
  `:unsubscribe` / `:resubscribe` calls to lose heartbeats, as the draft's
  test does.

The properties (`scenarios/shard_props.tla`) are stated over the shards'
own state: the rows of each shard's value table and pid index in `heap`,
the clocks and the tracker module's state in `st`.

| Scenario | Code | Result | States | Final outcomes |
|---|---|---|---|---|
| lost presence, untrack + track | upstream | counterexample | 8,838 | complete; observer lacks `"k"` with equal clocks |
| lost presence, update | upstream | counterexample | 8,838 | the same two |
| lost presence, both variants | both changes to `merge/3` | pass | 5,912 | complete |
| stale notification, both variants | upstream | counterexample | 3,748 | diffs and pid index do not add up, on every schedule |
| stale notification | higher clock only | counterexample | 3,748 | the same |
| stale notification | both changes | pass | 3,748 | complete |

Each check takes 40 to 60 s. Nothing in the scenario says in which order
the observer handles the two `transfer_ack`s; TLC finds it. In the
counterexample (`docs/traces/shard_t1_upstream.txt`, steps 243 and 246)
the observer handles the peer's ack and then the owner's, which is the
order the BEAM replay of step 9 uses.

    mix gla.check scenarios/shard_t1.exs

`test/step14_shard_model_test.exs`.

## What a pass means here, and what is assumed

- One scripted sequence of operations and losses per scenario; the
  schedule (every interleaving of the four processes and the driver) is
  explored exhaustively. Losses chosen by the checker are explored only at
  the `State` level (step 8 and 9), not yet with real shards.
- Delivery is one FIFO mailbox per receiver, messages enqueued when sent.
  All messages between shards pass through `Fix.Net`, so two messages from
  different senders can arrive in either order, and two from the same
  sender arrive in the order sent.
- No timers fire by themselves, no shard goes down, time stands still (so
  no replica is ever considered down).
- `Shard.list/2` is not called: it reads the shard's table from the
  calling process, and shared tables are not modelled. The properties read
  the table directly instead.

## Still missing in the framework

Monitors, links and exit signals as real behaviour (not stubs), timers
that fire on their own within a budget, `try`/`rescue`, shared ETS reads,
recursive functions with effects, gen_statem.
