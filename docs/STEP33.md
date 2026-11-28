# Step 33: the gaps

What steps 30 to 32 listed as not done. Each item is a small program
compared with the BEAM unless it says otherwise.

## Improper lists

A list whose last tail is not a list (`[a, b | t]`) is a term of the
model: `[h | t]` in both directions, `hd`, `tl`, `++`, `is_list` (true,
as on the BEAM), `length` (badarg), equality and order, as a literal.
Until now building one stopped the check.

- **`:dict` runs from its own source.** It keeps its pairs as
  `[key | value]`. Its hash, `erlang:phash/2`, is the scenario's to stub
  (any function into the range is a correct hash for it).
- **`sys:get_state/1`** of a GenServer or a gen_statem. The request goes
  through OTP's own `sys` and `gen:call`, whose tag is the improper list
  `[alias | Ref]`; the kernel's loop answers it `{ok, State}`, to that
  alias while it is one. Other `sys` requests (suspend, replace_state)
  still stop the check.

## gen_statem state enter calls

With `:state_enter` in `callback_mode/0` the callback is called with
`enter` and the state it comes from: after `init/1`, and after every
change of state, before any other event. With state functions and with
`handle_event/4`. A state timeout or a reply asked for in the enter call
works as elsewhere; the event timeout a transition asked for is not
cancelled by the enter call. An enter call that changes the state,
postpones or inserts an event ends the process, with gen_statem's
reason (`bad_state_enter_return_from_state_function`).
`test/step48_state_enter_test.exs`.

## Replay of processes started during the run

`GlaPlus.Replay` scripts schedule the processes a run starts (`spawn`,
a started GenServer, a supervisor's children), and gen_statem processes
of the scenario. The script runs on **one scheduler with itself at the
highest priority** and traces spawns: when a process is started, the
trace message makes the script runnable before the new process has run
anything, and it suspends it. The new process gets the model's name for
it (`spawned1`, `spawned2`, ... in the order they are started) and takes
its turns like the others.

`test/step49_replay_spawn_test.exs`: a starter, a counter (a started
GenServer) and two workers that each read the counter and write it back
plus one. Left to itself the program is fine, 20 runs of 20 (the second
worker starts after the first is done). The model finds the schedule
that loses an update; the script reproduces it, 5 runs of 5.

Limits: where the BEAM starts a process the model does not have (the
helper process of `GenServer.stop/1`, the partitions of a real
`Registry`) the names shift; the script says when a turn names a process
that does not exist. Scenarios with stubs, and timers, as before.

## Binaries below the byte

- **Fields of bits.** A run of integer fields that fills whole bytes
  (`<<fin::1, rsv::3, type::4, len::16>>`) is cut out of, or put into,
  the bytes it covers. A field can be the size of a later segment
  (`<<n::4, _::4, data::binary-size(n)>>`), and can be a literal to
  match.
- **`little` and `signed` integers** of whole bytes.

Not: a binary that does not end at a whole byte (a bitstring), a size of
a bit field that is a value, floats in binaries.
`test/step50_bits_test.exs`.

## Floats

TLC has no reals and its integers have 32 bits: the 53 bits of a double
do not fit, so IEEE arithmetic cannot be had. **A float is an exact
fraction** n/d in lowest terms: `/`, `+ - *` with a float, `trunc`,
`round`, `floor`, `ceil`, `float`, `abs`, comparison, `==` (an integer
equals a float of the same value) against `===`, floats as map keys and
in sorted lists. A literal is the fraction with the smallest denominator
(up to 10,000) that is that double; one that is none is not translated.

What this is not: `0.1 + 0.2 == 0.3` is true here. A result that depends
on how a double is rounded differs from the BEAM's, and every result
that uses a float says so in its assumptions. Numerators and
denominators beyond 30,000 stop the check as inconclusive. What servers
do with floats (a quarter of an interval, nine tenths of a limit, a
division that is truncated) comes out the same.
`test/step51_floats_test.exs`.

## The Enumerable protocol, streams

`Enumerable.reduce/3`, `count/1`, `member?/2` and `slice/1` are a case
on what the value is (a list, a map, a range, a MapSet, a function, a
`Stream`), each implementation from its own source; `Stream` and its
reducers come from source too. A function of `Enum` given a function or
a stream runs from `Enum`'s own source (written once per function, so a
module does not grow per call).

- `Stream.map`, `filter`, `unfold`, `take`, `drop`, `chunk_every`,
  `concat`, `with_index`, `take_while`, and `Enum` over them.
- A closure with effects handed to `Enum.reduce_while/3` (which goes
  through the protocol), and to `:maps.map/2` and `:maps.filter/2`
  (which now go over the list of the map's pairs, like `fold`).

The fallback is there only in a scenario whose code mentions `Stream`.
As first written it sat at every call of `Enum`, and a tracker scenario
without any stream went from 45 s to 214 s; the slow suite showed it.

Not: a stream whose function has an effect (the function is kept inside
the stream), so not `Task.async_stream`.
`test/step52_streams_test.exs`.

## Census

Infrastructure applications, 489 entry points in 129 modules:

| | entry points | whole modules |
|---|---|---|
| step 32 | 88% | 104 (81%) |
| bit fields, little-endian and signed integers | 93% | 106 (82%) |
| floats | 94% | 110 (85%) |
| closures with effects, as the compiler has them | 96% | 114 (88%) |

The last line is a correction of the census as much as new work: it
counted every closure with effects that goes to a library function as
missing. The compiler has run such functions from their own source since
step 22; what was missing were `Enum.reduce_while/3`, `:maps.map/2` and
`:maps.filter/2`. The census now asks the compiler
(`effect_closure_ok?/1`).

All 144 applications: 91% of entry points after floats (not recomputed
after the last line).

As before the count is static: a call is one the compiler translates or
one a scenario stubs. 15 modules are left: string functions (`URI`,
`Regex`, `String.downcase/1`; 4 modules), closures with effects in
streams and tasks (4), and one each of `:math.pow/2`, `net_kernel`,
`group_leader`, a module without debug information, and others.

## The tree with time passing at any moment

The kill scenario of step 31 with `clock: true` and one timer allowed to
fire, run by hand: **inconclusive**. TLC did not finish in 90 minutes;
it had explored 1,528,553 distinct states to depth 86 without a
violation and had 171,293 left on its queue (and a queue that was still
growing says nothing about how many more there are). With `clock:
:quiet` the same scenario is 80,142 states.

## Verification

On `81b0600`, alone on the machine: default suite 569 passed (33
minutes); slow suite 14 of 15 (53 minutes). The one failure was the
test's, not the model's: on that run the BEAM gave the pool-death
scenario's second outcome, which the model had predicted and three
earlier BEAM runs had not shown; the test now accepts either from the
BEAM and still requires both from the model.

## Still not done

- `Task.async_stream`, `Stream` with effects.
- `erlang:md5/1`, `group_leader/0`.
- Functions without steps are still written out at every call (only
  those with steps are written once). Measured on the shard scenario:
  the large ones that are written out many times
  (`Phoenix.Tracker.State.merge/3`, 24 times) call closures, and a
  function that calls a closure cannot become an operator without
  effects: the closure may have effects. What could be shared safely is
  small.
- Atoms a library makes at run time have to be written somewhere in the
  scenario's code: a TLA+ string cannot be made from bytes.
- More than one node.
