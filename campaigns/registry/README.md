# Registration lifetimes

From the repository root on Elixir 1.20.5 / OTP 28:

```sh
mix run campaigns/registry/model.exs
elixir campaigns/registry/beam.exs
```

The model runs the installed Registry with one partition, shared ETS and
a quiet clock. Pass `dispatch`, `duplicates`, `reclaim` or `replace` to select a case.

* Dispatch races the owner's unregister. The final lookup is empty in
  both orders. A callback which already has the list can still deliver
  afterwards. The check requires both outcomes and refutes the stronger
  rule that no callback can deliver after removal. Unregister alone is
  insufficient as a delivery barrier.
* Two concurrent registrants hold the same key until lookup and dispatch
  finish. Both reads must include both values exactly once. Batch order
  and the number of callback invocations are immaterial.
* Reclaim a unique key directly through `Registry.register/3` on receipt
  of the dead owner's DOWN. The BEAM run suspends the PID partition
  until the replacement owns the key, then resumes it and checks both
  indexes. The model explores cleanup on either side of registration,
  then uses a quiet-clock tick before checking.
* A server named through `:via` is killed. As soon as its monitor fires,
  start a replacement under the same name. The call must reach the new
  server even if cleanup of the first owner's entries is pending.
  The kernel handles the name registration at GenServer startup as a
  single operation, even with `:source`. This checks racing cleanup and
  routing, without exploring the ETS steps inside that registration.

The BEAM run forces both dispatch orders and runs all cases with one,
two and four partitions. It additionally kills a unique registry's PID
partition, waits for all the partitions to restart and checks that the
surviving owner has lost the old entry and can register anew. The model
does not exercise the multi-partition hash or this restart. These are
standalone experiments, outside the test tiers.
