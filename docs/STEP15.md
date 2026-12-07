# Step 15: review round 4

Two reviews of steps 13 and 14 and of the db_connection drafts. What they
found in the checker is fixed here; what they said about the plan is in
`docs/design/HLD_DRAFT_MERGED.txt`, sections 9 (roadmap, revision 4) and 15.

## Checker fixes

| Finding | Was | Now |
|---|---|---|
| A timer is started, the budget keeps it from firing, the timer is cancelled, the run finishes | pass, "exhaustive" | pass, **not exhaustive**: the cut is noticed in the state where the firing is suppressed, not only at the end |
| The same with a timer cancelled with `async: true` after another timer used the budget | pass, "exhaustive" | not exhaustive |
| `:erlang.cancel_timer(ref, async: true)` and waiting for the answer | deadlock in the model | `{:cancel_timer, ref, time_left \| false}` is sent: at once when there is no such timer, otherwise when the timer is dropped or has fired after all |
| Two uses of a shared table inside one `try` (or closure) | one step, pass "exhaustive" | still one step; the pass is **not exhaustive** and says "several uses of shared tables ran as one step" |
| A `try` whose `else` part or handler uses a table | joined with the protected part into one step | the protected part is a step of its own |
| `:ets.give_away/3` followed by a send | two messages enqueued in one step | `give_away` ends the step; a step that still does both marks the pass |
| `whereis` | `nil` for every miss, a pid accepted everywhere, dead processes kept their name | `:erlang.whereis/1` gives `:undefined`, `Process.whereis/1` and `:erlang.whereis/1` raise for a pid, a name goes with its process |

New scenario option `expect_exit: [name: reason]`: the process is meant
to end with that reason. It is then not a crash, and a run in which it
happens counts as finished, so a scenario about a client that dies can
pass without `allow_crash`.

Tests: `test/step24_review4_test.exs` (9).

Checked and left as it is: the order of two strings that were built at
run time. It stops the run as unsupported with a message; it never gave
a wrong order. TLC cannot compare strings, so this waits for strings as
byte sequences.

## What changed in the db_connection results

- Every run that reaches `Holder.done/4` (`update_element` then
  `give_away` inside one `try`) is now a pass marked not exhaustive.
  Nothing else changed outcome.
- The two client-death scenarios are passes with
  `expect_exit: [c1: :client_crashed]` instead of "vacuous".
- The deadline test asserts the reason of the second client's exit: the
  proxy's shutdown with a `ConnectionError`, or `:noproc`.
- The #355 test removes the fix from `6599057`; it shows that the checker
  notices that regression on the current code, not that it would have
  found the bug in the code of the time.

## The drafts

- Queued checkout: the candidate no longer sends the request to the
  proxy itself (later requests could overtake it); the body of the
  `%{holder: nil}` clause is a function that both places call.
- New observation, confirmed on the BEAM
  (`stale_client_after_disconnect.exs`): after a disconnect the proxy
  still has the process as its `client`, and a later shutdown reports it
  as "still using a connection" at whatever it is doing then.
- `badarg`: the candidate has its own message, and the draft says why
  `ConnectionPool` alone does not show the behaviour.

## What 80% takes

Recalculated per entry point (an entry point counts once, whatever
number of features it lacks); the table is in section 9.4 of the roadmap.
The frame stack alone moves infrastructure entry points from 54% to 60%;
with bytes, dynamic calls and the process dictionary 73%; 80% also needs
`Process.info`, `:proc_lib`/`:sys` and a group of small helpers. Whole
modules reach 60% with all of that.

## Loops with effects (first half of the frame-stack milestone)

A function that has effects and calls itself **as its last call** is now
translated: receive loops, a retry after a refusal, calls in a loop over
a list, two functions that call each other. The function becomes an
operator for that call site, with the caller's continuation built in, so
a loop runs on without anything growing and no stack is needed.

A call that is not the last one (`1 + count(n - 1)` with a send in
`count`) is reported as unsupported with that reason; it needs return
frames, the second half of the milestone.

`test/step25_effect_loops_test.exs`: six cases, outcome sets asserted
exactly and compared with runs on the BEAM (three interleavings of two
senders into a collecting loop; a hand-written server loop; `ping` and
`pong_wait` calling each other).

Acceptance from the roadmap: the db_connection scenarios run the real
`Holder.checkout/3`. The 25-line pool, the frozen clock and the stubbed
queue poll remain.

The census now counts a loop as blocked only when it calls itself from a
place that is not its last call. Infrastructure applications (493 entry
points, 131 modules in the local list, environment stubbed):

| | Before | With loops |
|---|---|---|
| Entry points that translate | 54% | 58% |
| Whole modules | 26% | 32% |
| Entry points blocked by effects in a recursive function | 91 | 29 |

The census is a little ahead of the compiler here: it also accepts a
loop the Erlang compiler made itself (a comprehension with an effect in
it), which the compiler does not translate yet.
