# Step 0 results

Step 0 of `docs/design/HLD_DRAFT_MERGED.txt` section 8: validate the kernel design with
hand-written models before writing a compiler.

Environment of these runs: Elixir 1.21.0-dev on OTP 28, OpenJDK 21.0.13.1
(`/opt/homebrew/opt/openjdk@21`), TLC from `tla2tools.jar` at release tag
v1.8.0 (reports version 2026.11.19.180144, sha256 `fdffef24…fa6713`).

## What was built

- `priv/tla/GlaTerm.tla`: term encoding, BIFs returning `Ok`/`Err`, outcomes.
- `priv/tla/GlaKernel.tla`: processes, mailboxes, GenServer loop, call/cast/
  reply, exits, overflow halt, terminal self-loop, generic properties.
- `test/hand_models/counter_{buggy,fixed}/GlaCode.tla`: hand-written models of
  the two counter fixtures, in the shape the compiler should generate.
- `scenarios/counter_props.tla`: the independent property.
- `lib/gla_plus/tlc*.ex`: JDK and jar selection, TLC runner, output parser.
- `test/witness/counter_witness_test.exs`: the lost update forced on the BEAM.

## Findings

1. **The two-field tagged record encoding fails in TLC.** The design draft
   proposed `[t |-> "i", v |-> 42]`. On the first real model TLC stopped with
   "Attempted to check equality of the function <<…>> with the value "read"":
   it compared the `v` fields before the `t` fields. Field order in TLC's
   records is not the order written in the spec, so my earlier ad-hoc test
   (which passed) proved nothing. The encoding is now one field named after
   the type, `[i |-> 42]`, `[a |-> "ok"]`, `[t |-> <<…>>]`: terms of different
   types differ in their field name. `test/tla/GlaTermTest.tla` checks 22
   mixed values pairwise, in one set, as function keys, in a state variable
   and under `SYMMETRY`.
2. **`Int` cannot be a constructor name** (clashes with `Integers`).
   Constructors are `TInt`, `TAtom`, `TTup`, …
3. **Module layout.** `GlaTerm` ← `GlaCode` (generated) ← `GlaKernel` ←
   property module ← `MC`, all by `EXTENDS`, with the generated module always
   named `GlaCode`. No `INSTANCE` needed.
4. **A wait-for edge must exclude a caller whose reply has already arrived**,
   otherwise "replied, then called back" looks like a cycle.
5. **TLC stops at the first violation**, so the set of terminal outcomes has
   to be collected in a separate run without the user's invariants.

## Results

| Check | Result |
|---|---|
| Term encoding test | passes |
| Buggy counter, `NoLostIncrement` | violated, 12-state trace |
| Buggy counter, terminal counter values | exactly {1, 2} (85 states generated, 57 distinct at the violation) |
| Repaired counter, `NoLostIncrement` | passes, 35 generated / 22 distinct, depth 8 |
| Repaired counter, terminal values | exactly {2} |
| Repaired counter, success reachable (`GlaNotSuccess` violated) | yes |
| Mailbox bound 1 instead of 2 | halts with `overflow`, reported via `GlaNoHalt` |
| BEAM witness, buggy, gated | both clients `:ok`, final state 1 |
| BEAM witness, repaired | both clients `:ok`, final state 2 |

## Not done

- **Lynx baseline (7e).** Not run. Lynx is cloned and Lean tooling is
  installed, but its concurrent checks are stated as laws with hand-written
  Lean proofs (`Lynx.concurrent_of_check … (by lynx_kernel)`), and a GenServer
  never reaches a terminal configuration unless stopped. Getting a fair
  comparison means writing and debugging such a proof for the fixture; that
  was left out of this step.
- Symmetry is exercised by the term test only; scenario models do not use it.
