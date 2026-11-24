# Step 3 results

Message ordering across processes, and selective receive in the kernel.

| Scenario | Result |
|---|---|
| Client casts to a relay (which casts `:set` to the worker), then calls the worker | `ReadsWhatItSet` counterexample in 5 steps: the call overtakes the relayed cast. Terminal results {`:set`, `:unset`} |
| Client casts `:set` to the worker itself, then calls it | pass, always `:set` (same sender, order kept) |
| Repair: synchronous chain through the relay | pass, always `:set` |
| A repaired and a buggy client together | repaired client always reads `:set`; buggy one reads either |
| Cast arrives while the server waits for a nested reply: is that interleaving reachable? | yes (probe invariant violated) |
| Same scenario, real property | pass; the server's log is `[:worked, :noted]` or `[:noted, :worked]`, the cast is never handled during the call and nothing gets stuck |

The missing-clause crash planned for this step is covered in step 1
(`a request with no clause crashes the server`).

Added: lists (`[h | t]`) and tuples as server state, `handle_cast`,
client-side `GenServer.cast`, three- and four-process scenarios.

## Not done in this step

- **Folded vs unfolded comparison.** The compiler ends an action at every
  effect, so there is no folded encoding to compare against yet. This is
  finer than the one-enqueue rule needs (a callback that casts once and then
  returns takes two actions).
- **Pairwise delivery mode.** Only immediate enqueue exists.
- **BEAM witnesses** for the relay race and the busy server.
