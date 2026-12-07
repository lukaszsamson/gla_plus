# Step 13: review round 3, `try`, and library code from its own source

Two reviews of steps 9 to 12 and of the census found errors in what a
result means. They are fixed first; then the first items of the new
roadmap (`docs/design/HLD_DRAFT_MERGED.txt`, section 9) are in.

## Checker fixes

| Finding | Was | Now |
|---|---|---|
| A process waits for a timer and the budget is used up | the run stuttered, so the check could **pass** | inconclusive: "the timer budget was used up with a timer still pending and a process is still waiting" |
| Any pending timer at the budget | every later state could stutter, which also hid real deadlocks | only finished runs stutter |
| A finished run with a timer still pending | pass, "exhaustive" | pass, marked **not exhaustive** with the reason (`exhaustive: false`, `limits`) |
| gen_statem: two timeouts of one kind in one action list | the earlier one could fire | the later one replaces it, for zero and positive times and named timeouts; `:infinity` cancels |
| gen_statem: a timeout fired while a message was queued, and that message cancelled it | delivered anyway | dropped, as OTP drops a late timeout |
| gen_statem: a zero event timeout with events queued | delivered | not started |
| gen_statem: several replies in one action list | sent in one step | one per step, so a caller can act on its reply before the next one is sent |
| A client whose function returned | stayed alive for good | exits with reason `:normal`: monitors and links are told, its tables are deleted. `keep_alive: [name]` for a client that stands for a long-lived process |
| `receive` in the closure of `Enum.map/each/reduce` | unsupported | compiled in place |
| `try` inside a guard | an error anywhere made the whole guard false | only the `try` it happens in |

`max_timer_fires: 0` means "timers never fire in this scenario"; a process
that waits for one is reported as such, not as a deadlock.

Tests: `test/step19_review3_test.exs` (14), each a reproduction of the
finding. The Shard scenario marks its driver `keep_alive`; nothing else
changed outcome.

## `try` / `rescue` / `catch` / `after`

For a protected part without effects (no send, call, receive or runtime
operation); with effects it is reported as unsupported until the frame
stack of milestone M4.

- An error now has a class (`error`, `exit`, `throw`), a reason and **the
  heap as it was when it was raised**: a table written before the raise
  stays written, and an `after` block runs once.
- A handler gets, in place of the stack trace, a value that only allows
  raising the same class again (`reraise`, the end of an `after`).
  `__STACKTRACE__` is an empty list.
- An uncaught `throw(x)` ends the process with `{:nocatch, x}`.
- `raise Mod, msg` for built-in exceptions makes the struct;
  `Exception.normalize/3` knows `:badarg` and `:badarith` and wraps other
  reasons in `ErlangError`, which is what `rescue ArgumentError` and
  `rescue e` need.
- The model's own stops (integer bound, unsupported code) are never
  caught.

`test/step20_try_test.exs`: 12 functions whose result in the model equals
the BEAM's, among them the pattern `DBConnection.Holder` uses for a table
that is gone.

## Library code from its own Core Erlang

`:queue`, `:lists`, `Enum`, `:orddict`, `:ordsets`, `:proplists`, `Range`
and `Stream.Reducers` are now translated like application code wherever
no hand-written operator covers the function. That needed one compiler
feature: `letrec`, the local loops the Erlang compiler makes out of list
comprehensions and of `lists:foldl` and friends, compiled as operators
without effects that take the variables they capture as parameters.

`test/step21_libs_test.exs`: 12 groups of calls (about 70 functions)
whose results equal the BEAM's. A function that reaches a protocol call
(`Enum.chunk_every/2` goes through `Enumerable.reduce/3`) or a hash
(`:dict`) is reported as unsupported when a run gets there.

## Census corrections

See `docs/SURVEY_OSS.md`: three measures instead of one percentage
(entry points, whole modules, protocols checked end to end), figures per
application, gen_statem state functions as entry points, logging code
dropped where the compiler drops it, effects reached through other
modules, application versions recorded.

## Still open from the reviews

- Client API functions are not walked by the census.
- The proposed Tracker change was not explored with a replica going down.
