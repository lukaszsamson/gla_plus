# Step 1 results

The compiler: Core Erlang → `GlaCode.tla`, checked with TLC from
`mix gla.check <scenario.exs>`.

## What was built

- `GlaPlus.Loader`: compiles fixture files with debug info and extracts
  `:core_v1`. (`mix test` turns debug info off; the loader turns it back on.)
- `GlaPlus.Compiler`: compile-time CPS translation. Pure code becomes one
  expression; each effect ends it with an outcome naming the continuation
  segment and its live variables. Join points keep code after a multi-clause
  `case` from being duplicated. Untranslatable code becomes `OUnsup`, and TLC
  decides whether it is reachable.
- `GlaPlus.Emit`, `GlaPlus.Scenario`, `GlaPlus.Check`, `mix gla.check`: emit,
  run, classify (counterexample / pass / unsupported / inconclusive), vacuity
  probe, terminal observations, trace in Elixir terms with file:line, manifest.

Supported Core Erlang: literals, variables, tuples, cons, maps (construction,
update, patterns with literal keys), `let`, `seq`, multi-value `case` with
guards, local and cross-module calls by inlining (no recursion), `match_fail`,
the guard `try` wrapper, a table of `erlang`/`maps` BIFs, `self/0`,
`GenServer.call/2,3`, `cast/2`, `reply/2`, `send/2`.

## Gate

| Check | Result |
|---|---|
| Buggy counter | counterexample `NoLostIncrement`; trace names the stale read (line 13) and the write (line 14); terminal values {1, 2} |
| Repaired counter | pass; terminal values {2}; 22 distinct states, same as the hand model |
| No hand edits to generated files | yes |
| Mutation: reply `:error`, count still right | counterexample (count alone would pass: terminal {2}) |
| Mutation: `n + 2` | inconclusive at the declared integer bound; counterexample with a wider bound |
| Mutation: wrong return tuple | `NoCrash` counterexample, `{:bad_return_value, …}`, no user property needed |
| Mutation: request with no clause | `NoCrash` counterexample, `:function_clause` |
| Mutation: `IO.puts` in the callback | unsupported, with file:line and call chain |
| Integer / mailbox bound too small | inconclusive, never pass |
| Differential (7c): 9 pure functions, 31 inputs, BEAM vs compiled TLA+ | all agree, including exits |
| Refinement (7g): repaired counter vs abstract counter | refines |
| Refinement with `n + 2` | violated |
| Refinement with wrong reply | still refines; only the reply property catches it |

## Scaling (wall time includes two JVM starts: main run and vacuity probe)

| clients | buggy, distinct states | ms | repaired, distinct states | ms |
|---|---|---|---|---|
| 1 | 8 | 875 | 6 | 830 |
| 2 | 57 | 881 | 22 | 865 |
| 3 | 606 | 1037 | 94 | 930 |
| 4 | 8457 | 2392 | 458 | 1120 |

The buggy rows are explored without the property, so the whole graph is
visited. No symmetry reduction is used.

## Findings

- TLC config files do not accept negative numbers; bounds are defined in the
  root module and substituted.
- Elixir compiles guards to `try … catch → false` in Core Erlang.
- `use GenServer` default callbacks are recognised by their source file and
  replaced by their behaviour (bad call/cast stops the server; an unexpected
  message is ignored).
- On the engine question (7g): the refinement check and the reply property
  catch different mutations. Neither subsumes the other.

## Limits

No recursion, closures, `try` outside guards, binaries, floats. No folding of
a send with the code after it: every effect ends an action, which is finer
than the one-enqueue rule requires. Call timeouts are treated as infinite and
recorded as an assumption in the manifest.
