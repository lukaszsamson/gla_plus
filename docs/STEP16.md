# Step 16: return frames, and `try` around effects

The second half of roadmap milestone M4. Three shapes that stopped a run
as unsupported are translated now, and with shared tables two shapes that
ran as one step are cut into steps.

| Shape | Before | Now |
|---|---|---|
| `try` around a send, a call, a receive | unsupported | translated |
| a function with effects that calls itself from a place that is not its last call (`1 + count(n - 1)`) | unsupported | translated |
| a closure with effects called through a variable (`done.(ref, err)`) | unsupported when the effect is reached | translated |
| an Erlang comprehension with effects (`[P ! X \|\| X <- L]`) | unsupported | translated |
| two uses of a shared table inside one `try` | one step, pass marked not exhaustive | two steps |
| two uses of a shared table inside one closure that the code calls | one step, pass marked not exhaustive | two steps |

## `try` in process code

The handler of a `try` becomes an operator that takes class and reason.
The protected part is compiled like any other process code, so effects in
it end steps as usual, and wherever it raises, the handler is what
follows. Three ways an exception gets there:

- **raised by the code** (`throw`, `exit/1`, a failed match, an operator
  that returns an error): a call of the handler, in the same step;
- **raised by the effect itself**: a call to a process that is gone or
  that dies before answering, a send to a name nobody has, `link/1` to a
  dead process, a bad argument of a runtime call. The kernel resumes the
  effect's continuation with the exception in its environment, and the
  continuation runs the handler;
- **raised in code called through a return frame** (below): the kernel
  takes it to the nearest frame whose continuation is inside a `try`.

A handler that does not match raises again, to the next `try` out or to
the end of the process. The model's own stops (integer bound, unsupported
code) are never caught.

Every `try` in process code is compiled this way, with or without effects
in it: whether a closure called in the protected part has effects is only
known when it is called. Inside a closure that a library function calls,
and inside a recursive function without effects, a `try` is still one
expression, as in step 13.

`test/step26_try_effects_test.exs`, 12 cases compared with the BEAM:
`GenServer.call` to a server that stops without answering and to one that
is gone, with a handler that takes the exit and one that does not; a send
to an unregistered name; a throw after a send and a receive; `after` on
both ways out with the order of its sends; nested handlers; a `try` in a
loop over servers; an error, an exit and a throw after an effect;
`link/1` to a dead process; a callback that protects its call to another
server; a recursive call inside the protected part.

## Return frames

A process has a stack of frames, each naming a segment and its
environment. A call that needs one evaluates the callee's first step and
pushes the rest of the caller as a frame. When the callee returns, the
kernel continues in the frame's segment **in the same step**; an
exception the callee does not catch goes up to the nearest frame inside a
`try`. So a frame adds no states of its own: steps still end at effects
only.

Used for:

- **a recursive call that is not the last call.** The function is
  compiled once more as process code of its own; inside it a last call
  is a plain call of that operator, any other pushes a frame. Loops that
  only call themselves last still need no frame (step 15).
- **a closure with effects.** Such a closure is compiled twice: as an
  expression (for library functions that call it) and as process code. A
  call through a variable in process code tests which kind the value is:
  one with effects goes through a frame, any other is evaluated in place
  as before.
- **local loops with effects** (what the Erlang compiler makes of a
  comprehension).

The stack is bounded: `bounds: %{max_stack: 16}` by default, and going
over it ends the check as inconclusive ("stack bound exceeded"), like the
mailbox and integer bounds.

`test/step27_frames_test.exs`, 12 cases: counting and collecting
recursions (every order of two senders into a recursion with a receive at
each level), closures chosen at run time, a closure that calls a server,
an exception out of a closure caught by the caller and one nobody
catches, a `try` around the recursive call where the handler of one
particular level takes the exception, a call to a dead server inside a
closure caught by the caller, two Erlang comprehensions, the stack bound,
and the lost update inside one closure.

## What changed in the db_connection results

`Holder.done/4` (`update_element` then `give_away` inside one `try`) and
the closures the proxy hands to `pool_done/6` (`&Holder.disconnect/2`,
`fn pool_ref, _ -> Holder.checkin(pool_ref) end`) are cut into steps. No
run has a step with more than one use of a shared table any more, so
every pass is exhaustive for its scenario and bounds again. No outcome
changed. State counts are in `docs/STEP14.md`.

## Census

Recursion with effects and `try` around effects are no longer counted as
blocking. Of closures with effects only those handed to a library
function outside the application still are (27 entry points in the
infrastructure set).

Infrastructure applications, environment stubbed (489 entry points in 129
modules; the local list changed by a few entries since step 15):

| | Step 14 | Step 15 | Now |
|---|---|---|---|
| Entry points that translate | 54% | 58% | 60% |
| Whole modules | 26% | 32% | 34% |

What blocks most now: binary matching (55 entry points), BIFs that need
bytes (51), dynamic calls (41), `String` functions (34), closures handed
to library functions (27), binary construction beyond strings (26), the
process dictionary (23). Projection with each group credited in full:
bytes and `String` 69% of entry points and 45% of modules; dynamic calls
and the process dictionary 74% and 51%; `Process.info`, `:proc_lib`,
`:sys` and small helpers 82% and 64%.

## Limits

- A closure with effects that is handed to a library function (`Enum.map`
  with a closure held in a variable, a recursive function without effects
  of its own that calls its argument) is called from an expression: the
  effect stops the run as unsupported, and several uses of a shared table
  in it are one step, which the result says. Loop calls with the closure
  written at the call (`Enum.each(list, fn ... end)`) are compiled in
  place as before.
- A `try` inside such a closure or inside a recursive function without
  effects cannot have effects in its protected part.
- Exit reasons of failed effects are the model's: `:noproc` and
  `{:down, reason}`, where the BEAM has `{:noproc, {GenServer, :call,
  [...]}}` and `{reason, {GenServer, :call, [...]}}`. A handler that
  takes any exit behaves the same; one that matches on the reason does
  not.
- With shared tables a step still ends after every library operator and
  loop, whether it used a table or not: more states than needed, nothing
  missed. `give_away` still sends through a side channel of the heap.
  Both are what is left of M4.
