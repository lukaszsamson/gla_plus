# Step 19: a clock

Until now time was not modelled: a timer could fire at any moment, and a
scenario that needed the time to move had to move it itself (the table of
step 18). The scenario option `clock` makes time part of the model.

## What it does

- The kernel has a clock, starting at 0. It **jumps to the moment the next
  timer is due**; other moments do not exist in a run. Only timers that
  can still fire (their budget is not used up) draw it on, so time stops
  when the budgets are spent.
- A timer fires **when its time has come**, and after the earlier timers
  for the same process; then at any later moment (the message can be
  late). `start_timer/4` and `send_after/4` with `abs: true` name a point
  in time. The idle timeout of a GenServer and gen_statem timeouts are
  timers like the others.
- `System.monotonic_time/0,1` and `:erlang.monotonic_time/0,1` read the
  clock, in one unit for every caller (`System.convert_time_unit/3` is
  the identity). `cancel_timer` reports the time that is left.
- A timer beyond the integer bound ends the check as inconclusive
  ("clock bound exceeded").

Two modes:

| | When the clock moves | Use |
|---|---|---|
| `clock: true` | at any moment | everything real time allows, a process delayed between two statements included: two timers started one after the other can arrive in either order |
| `clock: :quiet` | only when no process can take a step and every timer that is due has been delivered | "code takes no time", listed as an assumption of the run. Far fewer states; what the BEAM does on an idle machine |

Without the option nothing changes.

`test/step29_clock_test.exs` (15 cases): two timers, a measured wait, the
time left of a cancelled timer, an absolute timer, a deadline compared
with the clock, an idle timeout against a timer. With `:quiet` each has
the one outcome the BEAM gives; with `true` that outcome is among the
ones found, measured waits are never shorter than the timer, and the
two-timers case has both orders.

## The real ConnectionPool with the clock

The scenario of step 18 without the hand-moved clock: `c1` holds the
connection until a timer of its own at 1600, `c2` is queued behind it
with the deadline 1500. The pool's **queue poll is on** (it may fire
once, at 2000); the idle ping is still held at zero.

| Clock | Code | Result | States |
|---|---|---|---|
| `:quiet` | `6599057` | `c2` is always refused ("deadline reached while in queue") | 6,779 |
| `:quiet` | before #357 | `c2` gets the connection in some runs | 2,329 |
| `true` | `6599057` | `c2` is always refused | 1,760,069 (14 minutes; in the slow suite) |

The passes are marked not exhaustive: after the poll has fired once it
is started again, and that second firing is outside its budget.

With `clock: true` the clock can pass 1500 and 1600 while `c1` or the
pool is between two steps, the deadline message can be late, and the
poll can fire before or after the checkin: the property holds in all of
it, at 260 times the states of the quiet run.

## A request dropped from the queue

`c1` holds the connection until 4500; `c2` waits behind it without a
deadline; the poll may fire twice (2000 and 4000). At the second poll
the pool finds that nothing has moved for longer than its target and
drops the request (`timeout/5`, `drop_slow/3`: `:ets.select/2` and
`select_delete/2` with a guard, a reply per dropped request). `c2` gets

    connection not available and request was dropped from queue after 4000ms. ...

in every run (`:quiet`, 1,469 states), the library's own message with
its line breaks. For that, strings in the model now carry newlines,
quotes and backslashes (written with `%` inside TLA+, turned back in
results).

## Limits

- Time has only the moments at which timers are due. A deadline that no
  timer marks (an absolute deadline passed to a function, with no timer
  near it) is never crossed; the scenario has to start a timer there.
- `receive ... after` and call timeouts are not tied to the clock: they
  may happen at any moment, as before.
- One clock and one unit: native time and milliseconds are the same.
- The idle ping is held at zero in every run.
