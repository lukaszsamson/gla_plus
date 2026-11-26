# Step 22: review round 5

Two reviews of steps 15 to 21. Every finding below was reproduced before
it was changed; tests are in the files named.

## Disagreements with the BEAM, fixed

| Input | BEAM | Model before | Fix |
|---|---|---|---|
| `<<_::utf8>>` against `<<0xE0, 0x80, 0x80>>`, a surrogate, a value above U+10FFFF | no match | match | the UTF-8 rules for the second byte; a surrogate cannot be built either |
| `binary_part("abc", 2, -1)` | `"b"` | crash | a negative length takes the bytes before the position |
| `String.length("é")`, `String.length("\r\n")` | 1, 1 | 2, 2 | ASCII is counted with CR LF as one; other text stops the run (graphemes need the Unicode tables) |
| `System.convert_time_unit(1, :second, :millisecond)` | 1000 | 1 | real conversion; the model's native unit is the millisecond, which is also the clock's |
| `String.to_existing_atom("nope")` | `ArgumentError` | run stopped as unsupported | raises; "existing" means an atom of the scenario's modules (all of them, not only the code a run reaches) |

`test/step31_bytes_test.exs`, "review round 5" (14 cases).

## The clock and what waits on it

- **`receive ... after T` and `GenServer.call(_, _, T)` follow the clock.**
  Both could happen at any moment, clock or not. With `clock: :quiet`
  that was wrong in the worse direction: a process waiting with a long
  `after` counted as able to step, so the clock did not move, the
  earlier timer never fired, and the only outcome was the timeout. Now a
  wait has the moment it is due; the clock moves to it like to a timer's.
  `test/step29_clock_test.exs`: a 10 ms timer against a 5 s `after`
  (`:quiet`: the message; `true`: the message, or the timeout when the
  message is late), the reverse, a call answered in time, a call that is
  not.
- **An idle timeout that a message has overtaken** no longer holds back a
  later timer for the same server.
- **The answer to an asynchronous `cancel_timer`** is a step of its own
  when the timer fired after all (it was enqueued together with the timer
  message), and respects the mailbox bound.

## Other fixes

- `apply(fun, args)` with the arguments in a list that is a value went
  through the expression path even for a closure with effects. It is the
  same code as `fun.(a, b)` now.
- The frame stack bound is checked while returns are taken through the
  frames, not only afterwards. (A recursion that goes deep before its
  first effect is still evaluated in one step, and can exhaust TLC's own
  stack: a limit, as for recursion without effects.)

## #357 as an invariant

The mutation tests asserted a pass and then looked for the bad outcome
among the terminal observations. A user of the checker would have seen
"PASS". `scenarios/dbconn_deadline_props.tla` states the property:

    NoGrantAfterDeadline == ~(Done(c2) /\ Result(c2) = TAtom("held"))

On `6599057` it holds in all four scenarios; with the fix switched off
the result is `COUNTEREXAMPLE NoGrantAfterDeadline` with the steps, for
the proxy and for the real pool.

Still true: the client function calls `Holder.checkout/3` and checks in;
it observes the grant, it does not go through `DBConnection.run/3` and a
user callback.

## Not changed

- `inspect/1` of maps and structs differs from Elixir (documented).
- The 64-candidate limit of calls with a computed target; one shared
  dispatch operator per arity would lift it.

## Closures with effects handed to library functions

The last structural limit of the compiler. `Enum.map(items, f)` with `f`
a closure that sends, `Enum.filter/2` with a closure that asks another
process, `:lists.map/2`, a recursive function of the application that
calls its argument: the library function was an expression, so the
closure's effect stopped the run (or, for a shared table, ran as one
step).

Such a call now runs the library function **as process code, compiled
from its own source** (one operator per function, called through a return
frame), so each effect of the closure is a step and the closure's
exceptions, receives and calls behave as anywhere else.

- When the closure is written at the call, or is known there to have
  effects, the call is compiled that way.
- When it is a value (the result of another function, a parameter), the
  call tests it when it happens. That test doubles the code of the call,
  so it is only compiled into programs that have a closure with effects
  at all: such a program is compiled a second time.
- "Has effects" is a property of the value: a closure that only calls a
  closure it captured has effects when that one has.

`test/step32_library_closures_test.exs` (12 cases, compared with the
BEAM): `map`, `each`, `reduce`, `filter`, `find`, `any?`, `flat_map`,
`:lists.map`, a map as the enumerable, a recursive function of the
application, a closure without effects through the same call sites, and
two processes inside `Enum.map` at the same time (all 6 interleavings of
their sends).

Limits: a closure with effects stored inside a data structure that a
wrapper closure captures is not seen as having effects (the run stops as
unsupported when the effect is reached). With atom keys a map is
enumerated in term order here, in the BEAM's own order there.

Cost: the default suite takes about a third longer (two compilations for
programs with such closures, twelve new explorations).

**A correction to the census.** It counted a closure handed to any
function outside the application as blocked. Most of those functions
(`:telemetry.span/3`, a repo's `transaction/2`) are replaced by stubs in
a scenario, and a stub is Elixir code of the scenario: the closure it
calls runs as process code already. Oban's six "one group away" modules
were this. Only closures handed to library code the compiler translates
itself were a limit, and that is what this step removes.

## What 80% means, and the order of work

Both reviews say the same about the target: plan by **whole modules**,
not entry points, and test coverage against real client-to-server
protocols. On the 489 entry points / 129 modules of the local list the
state is **73% / 50%** after this step (72% / 47% before it); 64 modules
are not whole, **36 of them lack exactly one feature group**:

| One group away | Modules |
|---|---|
| `:proc_lib` / `:sys` | 6 (cowboy's loop handlers, hackney_stream) |
| process information and housekeeping | 4 (among them `DBConnection.Connection`) |
| ETS operations still missing | 3 |
| Registry / pg / global | 3 |
| Task | 3 (`NimblePool`, `Phoenix.Presence`) |
| dynamic calls still missing | 3 |
| small helpers, pure BIFs, `String` | 6 |
| others, one each | 8 |

The earlier projection ("83% of entry points and 64% of modules with
process information, `:proc_lib`/`:sys` and helpers") credited groups in
full and is not a plan; a reviewer's recalculation on another selection
gave 74% and 50% for the same groups. The table above replaces it.

Order (roadmap revision 5):

1. DONE above: effects in closures handed to library functions.
2. A third protocol from another project: NimblePool, one worker and two
   clients, a queued client that cancels or dies while the worker becomes
   available.
3. The OTP gaps one observable operation at a time: the `Process.info/2`
   fields a branch reads (that finishes `DBConnection.Connection`, the
   stand-in of step 18), `:sys`/`:proc_lib` through one real receive
   loop, the ETS operations of one registration protocol.
4. A narrow replay: one named counterexample (#357) as a generated test
   that fails on the affected version and passes on the control.
5. State space: time passing only where it can be observed, shared-table
   steps only for tables another process can reach.
