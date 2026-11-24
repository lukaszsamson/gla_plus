# Step 5: review fixes, and the first unmodified upstream module

## Review findings (GPT and Gemini reviews of 0171ac8)

Fixed, each with a regression test in `test/step4_review_regressions_test.exs`:

| Finding | Fix |
|---|---|
| A guard that leaves the integer range fell through to the next clause and the run passed | `GuardErr` stops the check: inconclusive. A real guard error still just fails the guard |
| `send/2` to an unregistered name passed and returned the message | exits with `badarg`, as on the BEAM; also for a destination that is neither pid nor name. A dead pid still drops the message |
| Valid OTP returns (`{:reply, r, s, {:continue, _}}`, timeouts, `:hibernate`) reported as `bad_return_value` crashes | reported as `unsupported` |
| `{:stop, reason, reply, state}` missing; state dropped on stop; a normal stop made a pass vacuous | implemented; state committed; normal exits allowed in the success probe |
| `NoWaitCycle` could fire although a third process holds the reply token | edges require that the callee still owes the reply, and the invariant is off whenever `GenServer.reply/2` appears (recorded as an assumption) |
| Run directory derived from an unvalidated scenario name, then deleted | names validated in `Scenario` and `RunDir` |
| Fixture cache keyed by path could check stale code | keyed by content; manifest records the digest of each translated BEAM |
| Survey counted every string literal as unsupported | printable strings no longer counted |

Not taken, with reasons:

- **A fresh directory per invocation.** Names are validated instead; runs with
  the same name still overwrite each other. Concurrent runs must use distinct
  names.
- **`CallerDown` exit reason.** OTP's is `{reason, {GenServer, :call, [...]}}`;
  the model uses `{:down, reason}`. Left until monitors are modelled.
- **NimblePool as the upstream target.** Superseded: the target is the user's
  own finding in `Phoenix.Tracker` (below).
- **Source locations threaded through the compiler context** instead of the
  process dictionary: not done.
- Gemini's claim that the survey flags `:erlang.error/1` was not correct; it
  already consulted the compiler's table.

## Target: the Phoenix.Tracker finding (T1)

`~/phoenix_test/verification/T1_ISSUE_DRAFT.md`: after heartbeat loss, an
observer handles two `transfer_ack`s; if the peer's (stale) one comes first,
`Phoenix.Tracker.State.merge/3` overwrites the newer entry in ETS (same
`{topic, pid, key}`), the newer tag stays in `clouds`, and the owner's ack
then removes the entry. Which ack is handled first decides the outcome: an
interleaving question over unmodified upstream code.

Priced with `GlaPlus.Survey.price/2` over the `State`, `Clock` and
`DeltaGeneration` functions the finding exercises:

| Needed | Sites | Status |
|---|---|---|
| Closures | 27 | done in this step |
| Recursive functions (`State.ors/2`, `State.foldl/3`, `DeltaGeneration.do_push/4`) | 3 | mechanism done; these three not yet exercised |
| `Enum.reduce/3`, `reduce_while/3`, `map/2`, `find/2`, `count/1`, `reverse/1`, `sort/1`; `:lists.reverse/1`; `++`, `--`, `max`, `min` | ~35 | done |
| `Map.*`, `MapSet.*` (translated from Elixir's own Core Erlang), `:maps.*`, `:sets.*` | ~40 | done for what `Clock` uses; `Map.get_and_update!/3`, `Access` not yet exercised |
| `map.field` on an unknown shape (`:elixir_erl_pass.no_parens_remote/2`) | 18 | operator written, not yet exercised |
| **ETS, private to one process**: `new`, `insert`, `lookup`, `delete`, `delete_object`, `match_object`, `select/1,2,3`, `select_delete` with match specifications | 17 | **not started** |
| `List.duplicate/2` | 1 | not started |

## What was built

- **Closures**: each `fn` becomes an operator returning `Ok(value)` or
  `Err(reason)`; a closure value carries its id, arity and captured values;
  a generated `ApplyFun` dispatches. `&name/arity` of a local function too.
- **Recursive functions** become operators (detected from the call graph)
  instead of being inlined. All generated operators are declared `RECURSIVE`
  up front, so definition order no longer matters.
- **Erlang term order** for all modelled types (`priv/tla/GlaLib.inc`), with a
  generated `AtomRank` over every atom the program contains. Replaces the
  integers-only ordering.
- **Library**: `Enum` functions as TLA+ folds over closures; `:maps`, `:lists`,
  `:sets` operations; `Map`, `MapSet`, `Keyword`, `List`, `Tuple` translated
  from Elixir's own Core Erlang. Map patterns with pinned keys.

Limits: closures and recursive functions cannot contain effects (send, call).
Maps and MapSets are enumerated in key order, which is what the BEAM does for
small maps with non-atom keys; recorded as an assumption in the manifest.

## Result

`Phoenix.Tracker.Clock`, unmodified, from phoenix_pubsub `8ebb24e` (the
revision in the finding): **139 inputs across 8 functions, the model's result
equals the BEAM's for every one** (`test/step5_tracker_clock_test.exs`).
The pinned checkout is cloned and compiled into `_gla/upstream` on first use.

Whole suite: 78 tests, about 100 s.

## Next, towards T1

1. Private ETS tables as process-local state threaded through pure code, with
   a match-specification interpreter in TLA+. Validate by comparing sequences
   of `State.join/leave/merge/extract/online_list` against the BEAM.
2. A three-replica harness (as in `tracker_replication_test.exs`) with message
   loss scripted and ack order left to the model checker; property:
   convergence of `online_list` after healing.
3. Check the two fix directions from the draft the same way.
