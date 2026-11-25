# Phoenix.Tracker: after a lost heartbeat, a replaced presence is never reported as left (`handle_diff/2` gets a join without the leave)

<!-- DRAFT for phoenixframework/phoenix_pubsub. Not filed. -->

### Environment

* phoenix_pubsub: main at `8ebb24e` (2.2.0)
* Elixir 1.21.0-dev, Erlang/OTP 28

### Summary

A process replaces its presence for the same `{topic, key}` (`Tracker.update/5`, or `untrack` followed by `track`). If another node misses the one heartbeat that carries the replacement and receives a later one, that node's tracker ends up listing the right presence, but its `handle_diff/2` callback is handed a join for the new metadata and never a leave for the old one.

An application that folds the diffs, which is what the callback is for, keeps the old metadata next to the new one indefinitely. The shard's pid index also gains a second row for the same presence.

No race is involved and no node is marked down. One lost heartbeat is enough, and the result is the same on every run.

This is separate from #<!-- number of the lost-presence issue --> (a live presence dropped for good), but it has the same root: `merge/3` inserting over an existing entry in `values`.

### Expected behaviour

The joins and leaves handed to `handle_diff/2` on a node add up to what `Phoenix.Tracker.list/2` returns on that node.

### Actual behaviour

On the node that missed the heartbeat:

```
Tracker.list:                     [{"k", %{n: 3}}]
sum of diffs given to handle_diff: [{"k", %{n: 1}}, {"k", %{n: 3}}]
rows in the pid index / values:    2 / 1
```

### Reproduction

At the level of `Phoenix.Tracker.State`, no processes or timing. Save as `test/phoenix/tracker/state_replaced_presence_test.exs` and run `mix test test/phoenix/tracker/state_replaced_presence_test.exs --exclude clustered`. Both tests fail on `8ebb24e`.

```elixir
defmodule Phoenix.Tracker.StateReplacedPresenceTest do
  use ExUnit.Case, async: true
  alias Phoenix.Tracker.State

  # What Phoenix.Tracker.Shard does around a heartbeat: take the delta that
  # is broadcast and start a new one.
  defp heartbeat(state), do: {state.delta, state |> State.reset_delta() |> State.compact()}

  for variant <- [:untrack_track, :update] do
    test "#{variant}: a presence replaced during a lost heartbeat is reported as left", config do
      a = State.new({:a, 1}, :"a #{config.test}")
      b = State.new({:b, 1}, :"b #{config.test}")
      {a, _, _} = State.replica_up(a, b.replica)
      {b, _, _} = State.replica_up(b, a.replica)
      pid = spawn(fn -> Process.sleep(:infinity) end)

      # b hears that a tracks "k"
      a = State.join(a, pid, "topic", "k", %{n: 1})
      {delta, a} = heartbeat(a)
      {b, joined, []} = State.merge(b, delta)
      assert [{{"topic", ^pid, "k"}, %{n: 1}, _}] = joined

      # a replaces it; b misses that heartbeat
      a =
        case unquote(variant) do
          :untrack_track -> State.leave(a, pid, "topic", "k")
          :update -> State.leave_join(a, pid, "topic", "k", %{n: 2})
        end

      {_lost, a} = heartbeat(a)

      # b hears the next one
      a =
        case unquote(variant) do
          :untrack_track -> State.join(a, pid, "topic", "k", %{n: 3})
          :update -> State.leave_join(a, pid, "topic", "k", %{n: 3})
        end

      {delta, a} = heartbeat(a)
      {b, joined, left} = State.merge(b, delta)
      assert [{{"topic", ^pid, "k"}, %{n: 3}, _}] = joined

      # b then catches up through a transfer, as the shard would request
      {b, joined2, left2} = State.merge(b, State.extract(a, b.replica, b.context))

      # b lists the right thing ...
      assert [{{"topic", ^pid, "k"}, %{n: 3}, _}] = State.online_list(b)
      assert joined2 == []

      # ... but nobody was ever told that %{n: 1} left,
      assert [{{"topic", ^pid, "k"}, %{n: 1}, _}] = left ++ left2
      # and the pid index has a row per value
      assert length(:ets.tab2list(b.pids)) == length(:ets.tab2list(b.values))
    end
  end
end
```

I also reproduced it with three real `Phoenix.Tracker.Shard` processes behind a test PubSub adapter that delivers and drops messages explicitly (no sleeps): the observer's `handle_diff/2` received two joins of `"k"` and no leave, and thirty healthy heartbeat periods later nothing had corrected it. I can share that test file.

### Cause

1. The node holds `"k"` under the owner's old tag.
2. The delta it receives next contains `"k"` under a new tag. The removal of the old tag was in the delta it missed, so `observe_removes/3` has nothing to remove yet.
3. `merge/3` does `:ets.insert(local.values, joins)`. The key of `values` is `{topic, pid, key}`, the same for both tags, so the new entry replaces the old one. The old entry is not among the returned leaves. `:ets.insert(local.pids, pids_to_add)` adds a second `{pid, topic, key}` row, because `pids` is a `duplicate_bag`.
4. When the removal of the old tag is observed later (through a transfer), `observe_removes/3` walks `values`, where the entry now carries the new tag, so it finds nothing and returns no leave.

### Possible fix

In `merge/3`, treat a join that overwrites an entry with a different tag as a leave of that entry as well: add the overwritten entry to the returned leaves and its row to `removed_pids`. The existing `removed -- added` arithmetic then keeps one row in `pids` and one entry in `values`.

```diff
     {clouds, delta, leaves, removed_pids} = observe_removes(local, remote, remote_map)
+
+    overwritten =
+      Enum.reduce(joins, [], fn {value_key, _meta, tag}, acc ->
+        case :ets.lookup(local.values, value_key) do
+          [{_key, _meta, old} = el] when old != tag ->
+            if Enum.member?(leaves, el), do: acc, else: [el | acc]
+
+          _other ->
+            acc
+        end
+      end)
+
+    leaves = overwritten ++ leaves
+
+    removed_pids =
+      Enum.map(overwritten, fn {{topic, pid, key}, _, _} -> {pid, topic, key} end) ++
+        removed_pids
```

With this the two tests above pass, and so do the 75 existing tests that run with `--exclude clustered`. I have not run the clustered tests.

On its own this does not fix the lost-presence issue, and the fix I tried for that one (dropping a join older than the held entry) does not fix this one; with both changes, both reproductions pass.

### Notes

* I have not tested the effect on `Phoenix.Presence` end to end. From reading the code I expect a client connected to the affected node to keep the old metadata for that key, and to keep showing the key after the process leaves, because the final leave only names the newest metadata.
* How it was found: by model checking TLA+ generated from the compiled `Phoenix.Tracker` modules, with a property that compares the diffs with the listed state. It then explored 256 patterns of heartbeat loss over three nodes; with both changes applied every pattern ends with the diffs adding up. That is a bounded check, not a proof.
