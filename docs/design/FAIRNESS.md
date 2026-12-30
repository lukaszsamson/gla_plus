# Fairness and the first liveness law: design note

Status: implemented. `eventually:` in step 192 (items 1, 2 and 4 of the
order of work below), `leads_to:` and `Laws.answered/1` in step 198 (item 3).
Where the implementation differs from the text, the text says so ("As built"). Plan
item 9 of `HLD_DRAFT_MERGED.txt`.

## What there is today

Every law is about a state: an invariant (`always:`), or a predicate of the
states in which a run has ended (`finally:`, `cover_finally:`). A program
whose processes never end (a server with a ticker, a consumer that polls)
has no ended run, so `finally:` says nothing about it, and a check of it is
"vacuous". A caller that waits for ever is found only as a deadlock, which
needs every process to be stuck.

`properties:` passes TLA+ text to TLC as `PROPERTIES`. The config has
`INIT` and `NEXT`, not `SPECIFICATION`, so the kernel states no fairness,
and a temporal property of a user is checked over all runs, also those in
which one process is never scheduled again.

## What is to be added

1. Two keys of a scenario, with Elixir predicates of the view as today:
   - `eventually: [{Mod, :p}]`: in every fair run `p` holds at some state.
   - `leads_to: [{{Mod, :p}, {Mod, :q}}]`: in every fair run each state
     with `p` is followed by one with `q` (or is one).
2. One law built on `leads_to`: `Laws.answered/1`, "a call that the server
   has taken is answered, or its caller has ended". It is the first law
   over runs that do not end.

The predicates are compiled as those of `always:` are. Nothing new is
needed in the compiler for them.

Since step 203 the law holds for each request: a variable in the checks
with this law has the reference of the request that a server still owes a
caller, and only the answer to that reference, or the caller's end, clears
it. A call that timed out, and one that ended with the connection, are not
answered. What follows is the form of step 198.

As built (step 198): `Laws.answered(server: [:alice, :bob])` gives one entry
of `leads_to:` for each caller. A predicate sees one state and cannot say
"this request", but a process waits in one call at a time, so its calls are
told apart by the caller. The view has a field for it, `gla_calls`, which is
there only for this law (`GlaCallOf` in the kernel).

## Which runs are fair

The property given to TLC is `GlaFair => P`. `GlaFair` is a conjunction of
weak fairness conditions. Weak, because TLC checks strong fairness at a
much higher cost, and a step of a process that is enabled stays enabled
until the process takes it in nearly all of the kernel.

Fair, one condition each:

- the steps of each process `p` (`GlaProcessStep(p, _)` without `Bury`):
  a process that can go on does;
- the delivery of each kind of signal on its way inside a node (`Reap`,
  `ReapNamed`, `ReapLink`, `Bury`, `LateDown`): what was sent arrives;
- a timer that is due fires (`Fire`), and time passes when nothing else
  can happen;
- the name servers and `:pg` scopes handle what they have (`GnStep`,
  `PgDeliver`).

Not fair, on purpose:

- faults: a cut, a node that stops or starts, a kill from outside. They
  can happen or not. Their number is bounded by the scenario, so a fair
  run has a last fault;
- what is on its way between two nodes while they are apart: it is lost
  or waits, as today;
- a choice of the environment (`choose`), a timeout of a call within its
  budget: either branch may be taken for ever.

As built (`GlaFair` in `GlaKernel.tla`):

- One condition for each pair of sender and receiver, not one for each kind
  of signal: a pair that talks for ever would meet the condition for all,
  and the message of another could wait.
- A cut is a step of the process whose code calls `Node.disconnect/1`. The
  kernel works out from the state whether the next step of a process is a
  cut, and asks nothing of the process then. It cannot do so for a cut in a
  callback of a gen_statem, in `terminate/2`, or directly behind a failed
  call or the start of a process: such a cut is certain.
- A kill from outside cannot be told from another step of the process whose
  code has `Process.exit/2`. It is certain, as that process's other steps.
- A condition asks for nothing in a run in which its guard is false again and
  again. So a guard must not wait for what others can do for ever. A timer,
  and what a `:pg` scope or a registry hears of a death, waited until nothing
  was on its way between nodes (or at all, with `async_signals`) until step
  216. Since then they need what a step of a process needs (`Calm`). The clock
  with `clock: :quiet` still waits for the others to rest: that is what it is.
- The timeout of a call is not certain, as the list says. A call that nobody
  answers then waits for ever, and `eventually:` can have a counterexample
  that the BEAM, where the call exits, does not have.
- `WF_vars(A)` is not used. TLC works out `ENABLED A` without keeping the
  values of `LET`, which took it more than 25 seconds for one step of code
  that calls `:global.trans` (588 states, checked in 1.4 s without it). The
  kernel has a predicate of the state for "the process can go on"
  (`GlaCanRun`), and weak fairness is written with that. Since step 198
  a test compares it with TLC's own answer in every state of 54 programs
  (`test/step198_can_run_test.exs`). That did not come to an end for programs
  with three nodes and `:global`. Since step 204 every condition is compared
  with the steps that `Next` has from the state, which needs no `ENABLED` of
  generated code (`test/step204_fair_steps_test.exs`, and
  `scripts/fair_steps.sh` for the scenarios of whole test files).

For `leads_to` the property is `GlaFair(0) => ([](p => <>(q \/ halt # <<>>))
\/ <>[]GlaCutOff)`. An entry whose `p` is true in no state is `:not_covered`.

Never fairness for a safety result: `always:` and `finally:` are checked
as today, without `GlaFair`.

## Runs that reach a bound

A run that reaches a bound (mailbox, stack, timer fires, call timeouts)
halts and stutters there. Such a run is not a counterexample of a
liveness law: nothing is known of what follows. So `P` for `eventually`
is `<>(p \/ halt # <<>>)`, and the result says how many halted states were
reached, as an inconclusive part, in the way a bound is reported today.
A pass with any halted state is "no violation within the bounds", not
"holds".

A run that has ended (`Ended`) stutters too. For `eventually` it is a
counterexample if `p` never held; for `leads_to` if a `p` is open at the
end. That is what a user expects: `finally:` and `eventually:` agree on
runs that end.

## What has to be settled by experiment first

1. **The VIEW.** The config has `VIEW view`, which leaves out `last` and
   writes three all-default functions as `0`. Two states with the same
   view have the same successors but for `last`, so a cycle of the graph
   of views is a cycle of states. Whether TLC 1.7.4 checks liveness
   correctly with a VIEW has to be shown on three small programs with a
   known answer (holds; fails by a cycle; fails by an ended run), each
   run with and without the VIEW. If it does not, liveness checks run
   without the VIEW and `last` is taken out of the state for them.
2. **Preferred steps.** With `node_steps` a step of a node goes first and
   others are not explored from that state (`KernelStep`). A liveness
   check runs with the steps apart (`forced_apart`), where every step is
   explored: fairness over a reduced graph is not fairness of the
   program.
3. **Cost.** TLC builds the graph of states and searches it for cycles
   for each fairness condition. Measure a server with three callers and
   a ticker (some thousand states) and the three-node step 96 program:
   time and memory against the plain check. If the larger one is more
   than ten times slower, liveness is documented as a check for small
   scenarios.
4. **Random search.** TLC's simulation does not check liveness. A scenario
   with `eventually:` or `leads_to:` and `search: {:random, ...}` is an
   ArgumentError.

### Answer to 1 (TLC 1.7.4, a module of three variables, 26 Dec 2026)

A ticker that never ends beside a server that answers once; `last` is
the name of the last step and is left out of the VIEW. Four properties,
each with and without the VIEW:

| property | without VIEW | with VIEW |
|---|---|---|
| fair server => answered | no error, 7 states | no error, 4 states |
| answered, no fairness | violated, stuttering at state 3 | violated, stuttering at state 2 |
| fair server => answered, the server stops instead | violated, stuttering at state 3 | the same |
| fair ticker => answered | violated, states 2, 3, back to 2 | violated, state 2, back to 1 |

The verdicts are the same. The trace is not: with the VIEW the loop goes
"back to state 1", the initial state, whose `last` no step can give
again. It is a loop of views. So:

- a liveness check keeps the VIEW only if the loop is printed from the
  views (the step that closes the loop is then shown without its
  `last`), or it runs with `last` in the view and pays for the larger
  graph. The cost measurement (3) decides.
- Without any fairness every `eventually` fails by stuttering in the
  first state where the predicate is false. A control "the same check
  without `GlaFair`" therefore shows nothing; the control is the check
  with the fairness of one process taken out.

**This answer was wrong: a liveness check with the VIEW can pass a program
that fails.** TLC keeps one step from a state to a state of its graph. Where
two processes lead from one state to the same view, the graph has the step
of one of them, and the other seems never to go on. No run is fair then, and
every property holds. The smallest example is `two_turners` of
`test/fixtures/eventually.ex`: two processes that turn a bit of a table over
for ever, and a predicate that is never true.

| | states | violated, for the fingerprints 0 to 9 |
|---|---|---|
| without VIEW | 31 | 10 of 10 |
| with VIEW | 19 | 0 of 10 |

The four properties above have one process that never ends, so they could
not show it. A liveness check has `last` in its states, although that costs
2.0 to 3.0 times as many (STEP41, step 192): the limit of twice the states
was meant for a VIEW that gives the right answer.

### Answer to 2 (step 192)

A liveness check takes the steps of a node apart and tries every step
(`Scenario.node_steps?/1` is false with `eventually:`). The reduced graph was
not tried: from a state with a preferred step it lacks the steps of the other
processes, so the fault of the VIEW is to be expected there too.

### Answer to 3 (step 192)

A server with three callers and a ticker: 470 states and 1.5 s without
`eventually:`, 1,297 states and 2.8 s with it, 421 MB and 850 MB. The small
programs of step 96 took 1.2 to 2.5 times as long. Its `:pg` program (146,464
states, 45 s) did not finish in 15 minutes. That is more than ten times
slower, so the guide says that liveness is a check for small scenarios. The
table is in STEP41, step 192.

## Counterexamples

A liveness counterexample is a prefix and a cycle ("back to state n"), or
a prefix that ends in stuttering. `GlaPlus.TLC.Output` reads the first
form's marker today as an unknown line. The result gets `kind:
:counterexample` with `trace:` as today and `loop: n`, the step the run
goes back to; the text says "from here the run repeats steps n to m for
ever" and which fair step never came, if TLC says.

No replay script for such a trace: real nodes cannot show "for ever".
Diagnosis is not extended for it.

## Tests

Small programs of our own, as for every law: a server that answers each
call (passes); one that drops a call after a crash of a worker (fails by
an ended run); one that puts a request back in its queue for ever (fails
by a cycle); a ticker beside a server (passes only with fairness of the
server: the control that `GlaFair` is used); a call cut off by a mailbox
bound (inconclusive, not a counterexample). The ticker test is also run with the fairness
of the server alone taken out, where it must fail by a cycle.

## Order of work

1. The three experiments on the VIEW, with the answer written here.
2. `eventually:` with `GlaFair`, the reading of a cycle, the five tests.
3. `leads_to:` and `Laws.answered/1`.
4. The cost measurement and the guide.
