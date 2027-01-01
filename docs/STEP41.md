# Step 41: review round 11; the loops written by hand, against the BEAM

Two reviews of 164644b (`BUGS_FABLE.txt`, about 60 entries with
probes; `BUGS_ASTRA.txt`, 17). Each entry is a program whose result in
the model differs from the BEAM's. Every one that was looked at
reproduced; none was refuted. What follows is what was done about each,
and what was not.

The regression tests compare with the BEAM: `test/step74_review11_test.exs`
(the kernel), `test/step72_terms_test.exs` (terms and sequential code),
`test/step73_models2_test.exs` (Regex, `Task.async_stream`, `:global`).

## GenServer

| | on the BEAM | the model had |
|---|---|---|
| a callback returns something that is no result | `terminate/2` runs with `{:bad_return_value, v}` and the state as it was | no `terminate/2` |
| `{:stop, reason, reply, state}` | `terminate/2` first, then the reply | the reply first: a caller could go on before the cleanup |
| `init/1` returns `{:error, reason}` | `start_link` gives that; the process ends with `:normal` | a bad return value (gen_statem too) |
| `{:"$gen_cast", m}` sent as a message | a cast | a message for `handle_info/2` |
| the tag of a call | `[:alias \| ref]` | the reference |
| `GenServer.reply({pid, :my_tag}, v)` | the message `{:my_tag, v}` | `badarg` |
| `{name, node()}` as a server, a destination, in `monitor` and `whereis` | the process with that name | nobody |
| `handle_call/3`, `handle_cast/2` of `use GenServer` | raise a `RuntimeError` | `{:bad_call, _}`, `{:bad_cast, _}` |
| `GenServer.call(p, m, :soon)`, `GenServer.call(123, m)` | `function_clause` | a call |

The message of that `RuntimeError` says "(this process)" where Elixir
prints the pid or the name.

## gen_statem

`terminate/3` is called now: after a stop, a stop request, the parent's
exit, an exception (with the reason as it was raised; the process ends
with the reason that has the stack trace) and a bad result. The earlier
notes said it was not modelled and that such a thing stops the check;
it did not stop it, the callback silently did not run.

A timeout of 0 waits in the process's own queue and is a timeout still:
a new time for it, a cancel, a change of state (the state timeout) or
any event (the event timeout) takes it out. It was an ordinary event
before, which nothing could cancel.

Also: the actions of a result that was thrown (`next_event`, timeouts)
are applied; the last of `:postpone` and `{:postpone, false}` counts;
`:"$keep"` is a state and data like any other; the reasons are
gen_statem's (`bad_return_from_state_function`, `bad_return_from_init`,
`bad_reply_action_from_state_function` after the replies before it have
been sent, `bad_state_enter_action_from_state_function`,
`bad_action_from_state_function` for a time below zero); a state with
no function is an error `undef`; `:gen_statem.call/2` waits for ever
and says `:infinity` in its exit reason; `{:clean_timeout, t}` and
`{:dirty_timeout, t}` are timeouts.

A timeout with the time `:update` stopped the check in this round; it
is modelled since (below, the wider generators).

## Process primitives

| | on the BEAM | the model had |
|---|---|---|
| `Process.monitor(self())` | a reference; no monitor, no alias | a monitor (and `:no_leftover_monitors` reported it) |
| `Process.exit(self(), r)` on Elixir 1.21 | `erlang:exit_signal/2`: a signal like any other, the caller goes on | the caller exits at once |
| `Process.whereis/1`, `GenServer.whereis/1`, then a use of the pid | the process can end in between | one step: the race was not explored |
| the table of a dead process with an heir | `ETS-TRANSFER` before the `EXIT` and the `DOWN` | after them |
| `send_after` to a pid that is gone; a timer whose process ended | no timer: `cancel_timer` is `false` | a timer |
| with `async_signals`: `exit(p, :kill)`, then `alive?(p)`; two signals | `false`; the first one | both orders |

`whereis` is a step where the code can be cut into steps. (Closures and
recursive functions were not, at this point; see step 79 and step 215.)

With `async_signals`, a process whose exit signal to another process
has not arrived yet waits for it. That keeps the order between the two
and gives up runs in which the sender does something to a third process
in between.

Which of `exit/2` and `exit_signal/2` `Process.exit/2` is, is asked of
the running Elixir (`:elixir_rewrite.inline/3`).

## Registry, :pg, :global

A registry was one process that did nothing and did not trap exits: a
process with a key that ended with any reason but `:normal` took the
registry with it, and then whoever had started the registry. It is two
processes now, the supervisor with the name and one partition, both
trapping exits:

  * `register/3` links to the partition and returns its pid;
  * an exit signal to the supervisor from anybody but its starter is
    ignored; when the starter ends, or the supervisor is stopped, the
    partition ends with `:shutdown` and that is what the processes with
    keys get;
  * `lookup/2` and `dispatch/3` list in the order of registration,
    `keys/2` the newest first;
  * `whereis_name/1` is for unique registries and is `:undefined` for a
    process that has ended;
  * `update_value/3` writes the entry even if its function unregistered
    the key.

**A registry takes two of the scenario's `max_spawns` now.** A scenario
that was at its bound stops as inconclusive and names the bound.

`:pg`: the newest member first, a list in its own order; with no scope,
`get_members` is `[]` and `join` / `leave` exit with `noproc` (`leave`
is `badarg` on OTP 29);
`leave(scope, group, [])` is `:not_joined`. `join(scope, group, [])`
makes an empty group on the BEAM; it stops the check.

`:global.set_lock(id, [])` and `del_lock(id, [])` do nothing.

## Task.async_stream, Regex

The stream's input was read again from the start for every element
(`Enum.fetch/2`): an input that counts, receives or reads a table ran
that many times. The model holds one suspended reduction now, as
`Task.Supervised.stream/7` does.

Translating that function from Elixir's source was tried, with the
redirect to the model removed: the translation of a three-line client
did not finish in 300 s. The stream is then a function value, and every
closure of the scenario has to be tried at each call. So the stream
stays a copy, and the two fixes of November to it cannot show.

Regex: POSIX classes with caseless and ucp; `[\d-z]` refused as PCRE
refuses it; `{n,m}` around something that can match nothing is that
many copies; a reference to a group that is still open, under a
repetition, is refused. A wider generator found one more (an empty
first iteration of a lazy `+`). 300,000 generated cases agree with
`:re.run/3`.

## Terms and sequential code

The exceptions of Elixir that are made from a keyword list or from
nothing have their fields (`e.key` of a `KeyError`, the message of an
`ArgumentError`): a `rescue e in KeyError -> e.key` was a crash. Two
closures made by the same code are equal. Atoms whose names differ by a
newline and a space are two atoms. `1 == 1.0` inside a tuple, a list or
a map. `node/1` of an atom is `badarg`. The ETS rows (`last/1` of a set,
map and `[a | rest]` patterns, `'$0'`, `select/3` in batches). And the
smaller ones of section F.

Where being exact costs more than it is worth the check stops instead
of passing with another value: `to_existing_atom` of a name the
scenario does not contain, `String.trim/1` and `inspect/1` of text that
is not ASCII, `inspect/2` with options, `raise` of a module in a
variable, a `-0.0` literal.

## What a finished run is

A state in which every process was quiet counted as the end of a run
while a timer that would still fire was pending. `finally`, the
observation of a finished run and `:one_outcome` saw it: a server with
one timer had two "outcomes". A run has ended when no timer can still
fire (one whose budget is used up cannot). `:no_leftover_timers` still
looks at the moment before.

Also: the default observation of `:one_outcome` tells a server that has
ended from one that has not; `{:pid, name}` inside a map argument is
the pid; a call that can still time out (the bound allows it) is not a
wait cycle; `view.started`.

The law of the supervision tree (step 40) passed with a replacement
child that had only tried to start. It asks now that the two new
processes are alive, with `view.started`.

## What followed from it

**`terminate/3` found something at once.** db_connection's connection
is a gen_statem with a `terminate/3` that calls the adapter's
`disconnect/2`. Until now the model ended the connection without it.
The large exploration of the pool's tree stopped on the first line of
that callback (`Exception.format_exit/1`, a text for people). That
function has a text of its own now, declared as an assumption, and the
callback runs.

**Generators for what is written by hand** (`test/step75_hand_models_fuzz_test.exs`,
in CI with the seed of the day): lists of gen_statem actions (timeouts
of 0 and their cancels, changes of state, `next_event`, `postpone`), a
Registry used by three processes, a `:pg` scope. They are the probes of
the two reviews made into programs that write programs. 60 gen_statem
programs on a second seed, and the first sizes of the other two, agree
with the BEAM; the generator itself wrote one program that never ends
on the BEAM (a postponed event that inserts a change of state), which
it no longer writes.

**A start and a stop with a finite timeout** (item 5 of the plan;
`test/step76_timeouts_test.exs`, five programs against the BEAM). Both
stopped the check before.

  * `GenServer.start_link(m, a, timeout: t)` (gen_statem too): while
    `init/1` has not returned the start may give up. It unlinks the
    process, kills it and returns `{:error, :timeout}`; the starter gets
    no `EXIT`; an answer the process still sends is dropped. Within the
    bound `max_call_timeouts`, like the timeout of a call; with the
    clock, when the time has come.
  * `GenServer.stop(s, reason, t)`: the time is for the answer to the
    request and then for the end of the server. When either does not
    come the caller exits with `:timeout`; the server keeps the request,
    ends when it gets to it, and its answer is dropped. (OTP takes what
    the answer took off the second wait; here the second wait has the
    whole time again.)

**A timer that has fired and whose message is not there yet** (item 4
of the plan). With `async_signals`, a timer of the program's own
(`send_after`, `start_timer`) fires in two steps: from the first,
`cancel_timer/1` says `false`; with the second the message is in the
mailbox. `Task.await_many/2` and `yield_many/2` before the fix of
#16020 (6b027706b) cancelled their timer and looked for its message
with `after 0`, which misses it in between:

| | Elixir 1.20.4 | main |
|---|---|---|
| `Task.await_many([task], 10)`, then the mailbox | `{[:done], :clean}`, `{:timeout, :clean}`, **`{[:done], {:stray, ref}}`** | the first two |

That is the fourth of November's fixes that a scenario with no
property tells apart (`test/step67_task_fixes_test.exs`). Without
`async_signals` a timer that fires has delivered, and neither Elixir
shows it. The two fixes of `DynamicSupervisor` in the same issue change
what its error reports say, which the model does not have.

**What depends on the OTP in use.** CI showed three of this round's
fixes to be one OTP's behaviour: `:pg.leave/3` of a scope that is not
there (an exit with `noproc` on OTP 27 and 28, `badarg` on OTP 29),
`spawn_link/1` of a function that takes arguments (a process that ends
with `badarity`; `badarg` in the caller on OTP 29), and POSIX classes
with caseless and ucp (PCRE2, from OTP 28). Each follows the OTP it is
compiled with.
And on Elixir before 1.21 the `exception/1` of `defexception` calls
`Kernel.struct!/2`; it was not recognised, and every `raise` of a
built-in exception stopped the check there. That was pushed without a
run on a released Elixir; the suite is run on two more pairs locally
before a push now.

**Wider generators** (item 2 of the plan; `test/step75_hand_models_fuzz_test.exs`,
with `test/step77_generators_found_test.exs` for what they found). Three
more: a gen_statem with a function per state, enter calls, `terminate/3`
and timeouts that fire; a Registry whose processes end with keys held;
the timers of a process (`send_after`, `start_timer`, cancel, read,
waits). Time is in these programs: the model's clock moves only when
nothing else can happen, and the generators keep 20 ms and more between
any two moments. About 150 programs on each of two seeds agree with the
BEAM, after these:

  * `receive do after t -> ... end` with no clause stopped the check.
    It is a wait now.
  * `repeat_state` stopped the check. It is `keep_state` with the state
    enter call made once more. As the result of an enter call itself it
    has no end on the BEAM, and stops the check.
  * With `clock: :quiet` the clock could move before a registry or a
    `:pg` scope had heard of a death: after a wait of 40 ms a lookup
    could still show the key of the dead process, and in some runs
    showed it to the end. The clock waits for that now.
  * A timeout with the time `:update` (it stopped the check, and was
    on the list below): the timeout of that kind that is running, as a
    timer, as a timeout of 0 in the queue or fired and in the mailbox,
    carries the new content; if none is running it is a timeout of 0
    with that content. Both gen_statem generators write it now.
  * (From the list below.) The `ArgumentError` for a registry that is
    not there, and for `update_value/3` and a `:via` name with duplicate
    keys, has Elixir's message.
  * The generator's own: a timer of 0 ms is not in the mailbox when
    `send_after` returns, on the BEAM. The model has both orders; the
    generator sets no such timer.

**Registry from Elixir's source** (item 3 of the plan;
`registry: :source` in a scenario, `test/step78_registry_source_test.exs`).
Elixir's `Registry` is translated like the scenario's code: its
supervisor, its partition (a GenServer that traps exits and owns the
tables) and the ETS tables are explored. It took five small things:
the atoms `Module.concat/2` makes for the partition and its tables
(the compiler adds them for every atom of the program),
`:erlang.phash2/2` into one bucket, `:erlang.unique_integer/0,1` (1, 2,
3, ... in the order of the calls), `:ets.take/2`, and a `spawn_opt:` of
`GenServer.start_link` that sets memory only.

Both Registry generators run on the model and on the source with the
same programs, and agree with the BEAM on both. From the source,
`select/2` and `match/3` are there, which the model does not have. The
model stays the default: it is two processes that do nothing, the source
is a GenServer that takes a message for every death.

A name by `{:via, Registry, _}` is the kernel's business (a start with
a name, a call to one). With the source it reads the registry's own
tables: the row Registry keeps about its one partition, and the rows of
the keys; a start with such a name writes what `Registry.register_name/2`
writes and links the new process to the partition.

Not with the source: more than one partition (the hash of a key
decides). That stops the check.

## The rest of the generators

What item 2 of the plan had left: `Registry.dispatch/3` and
`values/3` in both Registry generators, a generator of servers with
names by `{:via, Registry, _}` (started, started again under a taken
name, called, stopped with a reason, by `GenServer.stop/1`, killed), on
the model and on the source, and `:pg` members that end. They found no
difference; `Registry.values/3` was missing from the model and is there
now.

## A lookup of a name is a step everywhere

`Process.whereis/1`, `:erlang.whereis/1` and `GenServer.whereis/1` were
a step of their own only in code that had another effect. A recursive
function, a closure or the function of a loop whose only effect was the
lookup was read in one step, so two lookups in it always agreed: of
three outcomes of a process that gives its name up meanwhile, the model
had two. The lookups now count as effects (step 79). That was not yet
everywhere: a function that was named instead of written (`&Mod.fun/1`,
`&Process.whereis/1`), or a closure that reached its call through a term
or another function, could still run in one step. Step 215 has the rule
that holds now and its limits.

## Follow-up

Failed map BIFs now retain the arguments that Elixir uses to fill
`KeyError.term`. Large integer maps use the running BEAM's traversal
order within the generated rank table. OTP 27's global regex search
retries a nonempty alternative at the original search offset.

`task_stream: :source` runs the installed Elixir's stream code. With
asynchronous monitor delivery, an immediately exiting task can give
`:noproc` on Elixir 1.20.4. The atomic spawn and the supervised-task
handshake on Elixir main both preserve the exit reason.

The process view can record start and exit events. The named checks
cover permanent children and restart intensity. Two-node scenarios
cover local names and ETS, remote sends and monitors, disconnection
and reconnection. Two-node :pg scopes propagate membership changes and
resynchronise after reconnect. The :global lock model handles partial
acquisition, rollback and cleanup after a disconnect.

## The second round, checked (steps 82 to 84)

The second round of the two reviews (Fable G to I, Astra 18 to 36) and
two more (Carbon, Neon) were fixed in step 80 with seven tests and no
run of the whole suite. Every entry was run again on the BEAM and in
the model, about 150 programs. They hold, with these exceptions, fixed
here (step 84):

  * a kernel name of the fix (`own`) was a name scenarios may not use
    for a process, and the db_connection scenarios use it: 17 tests of
    step 23 failed;
  * the fix for an exception in a state enter call (terminate/3 gets
    the old state) also took the old state for a result that is no
    result, where the BEAM has the new one;
  * `Process.info(pid, :registered_name)` after `Process.exit(pid, r)`
    could still see the name: the request is a signal and arrives
    behind the exit signal;
  * `Process.link/1` did not wait for a link exit on its way to the
    process, as `monitor/1` and `alive?/1` do since the fix;
  * `:ets.setopts/2` with an option twice is badarg;
  * a `'$gen_call'` whose from is no `{pid, tag}` went to
    `handle_info/2`; the check stops.

Left as they are: without `async_signals` a link exit is trapped or not
as the flag was when the peer died (with the option both outcomes are
there); the fields of a `FunctionClauseError` and the long message of a
failed BIF (the guide says so); `GenServer.whereis({name, other_node})`
on one node.

A gen_server callback result `{:timeout, time, message}` is taken from
OTP 28; on OTP 27 it is a bad return value. The model follows the OTP
it runs on (step 85).

The two-node scenarios of step 81 asserted what the model says. Step 83
runs the same clients on two real `:peer` nodes: what the nodes show is
one of the model's outcomes, for all fourteen.

phoenix_pubsub #148 and #214 (step 82): the model computes what the
BEAM computes for the scripts of PR #213 and PR #215 -- the old value
listed after a stale transfer, a second row in the pid index, the
presence gone after the owner's transfer, `{:badmatch, 2}` for a leave
in between, and two replicas that disagree after the same two adds.
#148 is the loss the scenarios of steps 7 to 14 find by exploration;
they had no leave after the stale transfer and no presence added on two
replicas, so the crash and #214 were not in them.

The upstream revisions are now phoenix_pubsub 79d97f0 and db_connection
ee295a7 (v2.10.3; `ConnectionPool.start_link/1` takes its options in a
`DBConnection.SensitiveData`).

## The fourteenth review (step 85)

Two reviewers read steps 80 to 84. What held, and is fixed:

  * `:pg.which_groups/1` was sorted; the BEAM gave `[3, 2, 1]` for
    groups joined in that order. Every order is explored now, as for
    `:global.registered_names/0`.
  * `{:timeout, time, message}` from a gen_server callback: the model
    follows the OTP it runs on (`GlaOtp`), a bad return value before 28.
  * A supervisor that gives up ends with `:shutdown`; no check by name
    saw it. `:supervisors_alive`.
  * A run could count as ended before a `:pg` scope or a Registry had
    heard of a death (`PgForget`, `RgForget`); `Ended` waits for them, as
    the clock already did.
  * `registered:` with a name that is no process of the scenario failed
    in TLC; `Scenario.new/1` says so.
  * The comparison with two real nodes (step 83) replaced every pid by
    `:pid` and took any counterexample: pids are numbered by first
    appearance on both sides, and the verdict has to be a pass or more
    than one outcome.

What did not hold: `SuccessTerminal` does require that no timer is due
(through `Ended`), `Quiet` does exclude a started gen_statem, the
supervision checks do take `:undefined` and `{:restarting, pid}` for a
child's pid, and the resolver of a conflict is the smaller node's, as
two real nodes show (step 83). The two programs "stuck, not
investigated" of step 84 are a caller that waits for ever in a call
nobody answers: the verdict meant. The two with an outcome more than
the BEAM showed are two timers due at the same moment under
`clock: :quiet`, and an `EXIT` that may come before or after a call.

Stops the check now, not compared with OTP: a disconnect while a
custom resolver runs; a name conflict between two processes of one
node. Left: a server started under a global name is registered on both
nodes in one step; a dead holder's `:global` locks are released at its
death, not when each name server hears of it.

## Two nodes: a generator, laws, two libraries (steps 86 to 89)

Step 88 generates programs for two nodes: one script of steps, each
side doing one thing with `:pg`, `:global` names or `:global` locks in
its turn, and a partition in the middle with something done on each
side. They run on two real `:peer` nodes (three times each) and in the
model; what the nodes show has to be one of the model's outcomes. 106
programs of four seeds: all the same, and for about four in five the
model has one outcome, where that is equality. The last 30 also start
and kill a process of their own that is a member of a group. Not
generated: a process that dies with a name, a default resolver (it
kills), a lock asked of the other node while apart, a second join.

Step 89: laws are about the scenario's processes. `:no_leftover_locks`,
`connected` in the view of a property, and a resource under a lock
with a user on each node: exclusive while connected, not after a
partition, and not "while connected" either. The checks proposed for
`:global` and `:pg` themselves (names unique, memberships converge)
are properties of OTP, not of a program: they are the generator's
business.

Step 87, Oban 2.22.1, `Oban.Peers.Global` unmodified, a peer on each
node (telemetry, the notifier and the jitter of the backoff replaced):
never two leaders while connected; two after a partition; after a heal
both go on leading until the next election, and if both hold it at the
same moment both resign: each is refused on the other's node, and
`:global` deletes a refused request's lock on every node that granted
it, also where it was held before. Two real nodes do the same.

Step 86, phoenix_pubsub #148 and #214 as searches over
`Phoenix.Tracker.State`: the checker chooses the order of the merges
and whether a leave comes between; it finds the crash of the leave,
the lost presence and the two replicas that disagree, and each
schedule found runs on the BEAM with the same end. With "keep the
higher clock" the presence is kept in every order; a leave still
crashes in one (the stale transfer, then the newer delta, then the
leave). The leave there is `State.leave/2` on a replica that does not
own the pid, as in the script of PR #213; whether a shard does that
was not established.

`scripts/fuzz.sh` and `scripts/slow.sh` run what CI ran daily and
weekly.

A lock of a holder that a node lost is released when the nodes connect
again at the latest: the name server has the notification before
anything of the new connection. (The model let it stay beyond that,
which added runs to the heal of step 87 and took none away.)

Step 91: `:net_kernel.monitor_nodes/1` (a subscriber's `nodedown` and
`nodeup` are on their way like messages) and `:global.trans/2..4` (the
lock, the function, the lock given back). Four programs in the model
and on two real nodes; three have one outcome in both.

## phoenixframework/group (steps 90 and 93)

group (054b6cc), the replacement of Phoenix.Tracker, has models in
TLA+ written by hand, one per part of its protocol. The code:
`Group.Replica.Data` (the tables, the journal, the authority of a
peer) run by one process with every request chosen by the checker
keeps what three of those models say (the counts and the reverse index
equal the rows; nothing unapplied is pruned and no gap is left; a lane
is enabled only with the newest authority), exhaustively for small
bounds, and each property fails on a copy with one guard removed. No
fault was found.

`Group.Replica`, 6700 lines in one GenServer, where the replication
between two shards and the conflicts of the registry are, is beyond
the checker: its translation does not finish in 20 minutes, and cut
down by stubs it is a module of 280 MB that TLC does not get through.
Nothing between two shards was checked by the model; six plain tests
on two real nodes pass. That is the limit to work on: the size of the
generated module for one large callback module.

That limit moved (after step 93). Functions without steps above a
size are written once; the result of a call is bound by the parameter
of a LAMBDA (`GlaBind`) where it was bound by a set, whose variables
TLC's parser kept in the level constraints of every caller until it
ran out of memory; a matched variable gets no second name; no failure
branch follows an operator that cannot fail. One shard of
`Group.Replica`, cut down by stubs, is a module of 15 MB, and a join
and the read after it pass exhaustively in 20 seconds.

Step 94: a shard on each of two nodes. The shard's own turns are kept;
the priority turn is written as one clause (with its fifteen the module
was 81 MB and TLC did not read it; see step 95 below). Exhaustive within the bounds, with
the anti-entropy timer held: the shards find each other; a join, a
leave and a death arrive; the same key registered on both sides,
connected and across a partition, ends with one owner on both sides
and the other client refused or sent the exit signal; joins and a
death across a partition and its heal. A copy in which a shard prefers
its own node's claim is found. One run ends with the sides apart: a
join made before the peer has the shard's hello is in heads the peer
drops, and arrives with the next anti-entropy turn; two real nodes
show the same delay. Not checked: a busy link, snapshots, restarts,
leases, more than one shard a node, named clusters, subscribers,
registrations with equal times.

Step 95: the priority turn as it is written. Each of its fifteen
clauses calls `handle_info/2` and then the turn again, and a recursive
function with steps was an operator of its own for every call, with
the caller's continuation built in: fifteen copies of the callback,
and of every loop under it once for each copy above (`handle_info/2`
92 times, `install_replica_view/3` 1059 times). Such a function called
from a place that is not the last call of a loop is now process code
written once, and the rest of the caller waits in a return frame
(`GLA_SHARED_CALLS=0`: as before). A function without steps that is
not small and cannot be an operator, because a closure with effects
may get to it (`Enum.uniq/1` of what may be a stream; with tables
shared between processes every such function), is process code
written once as well (`GLA_SHARED_NOSTEPS=0`: written out at every
call), except in a property, whose value no kernel takes from a frame.
A return is taken in the step that makes it, so the searches are the
same, state for state, in every run of the suite but one.

That one, and a defect found on the way: the last continuation of a
piece of process code was the same term for every piece, so after a
second piece had been written inside the first, the first's own last
calls were not known as such and each went through a frame. A loop
written that way left a frame behind for every turn (`pg_wait/2` of
step 81 ran out of the 16 frames once it was process code). Each piece
has its own now. `source_task_stream` (step 81) has 8 055 distinct
states where it had 9 847, with the same result and depth: three loops
of `Task.Supervised` no longer pile up frames, and states that
differed only in those are one.

|                               | before            | calls            | and no-steps     |
|-------------------------------|-------------------|------------------|------------------|
| one shard (step 90)           | 15.3 MB, 18 240   | 13.6 MB, 15 564  | 8.0 MB, 10 061   |
|   translation, TLC, states    | 5.5 s, 15 s, 65   | 5.2 s, 11 s, 65  | 4.0 s, 7 s, 65   |
| two shards, a join, one clause| 21.4 MB, 26 231   | 14.0 MB, 16 185  | 8.4 MB, 10 611   |
|   translation, TLC, states    | 7.1 s, 28 s, 4 391| 4.9 s, 15 s, 4 391| 4.2 s, 11 s, 4 391|
| the same, fifteen clauses     | 75.3 MB, 94 882   | 14.0 MB, 16 188  | 8.3 MB, 10 614   |
|   translation, TLC, states    | 23 s, not read    | 4.6 s, 15 s, 4 391| 4.1 s, 11 s, 4 391|

(Bytes and definitions of the generated module; a machine that was
doing other things.) The key registered on both sides, connected, with
the fifteen clauses: 128 307 distinct states of 800 413, depth 201, as
with the one clause.

Looked at and left: the fifteen clause bodies as one join point (with
the calls shared the fifteen clauses cost 30 KB); `Enumerable.reduce/3`
written once (0.25 MB of 7.5 after the above). A definition that is
another one up to the names of its variables can be written as a call
of that one (`GLA_SHARED_DEFS=1`): 8.3 MB become 7.8, the translation
takes 2 s more and TLC is no faster, so it is off.

Step 97: a shard that is started again, and a frame that is not sent
(test/step97_group_restart_test.exs; its @moduledoc has the laws, the
numbers and what is still replaced). In Group the generation is made by
`Group.Replica.Data`, which owns the tables, so there are two restarts:
a shard alone (tables, generation and members go on; the shard reads its
state again and monitors the members again), and Data with the shards
(new tables and a new generation; the members of the old one are members
nowhere, and the peer purges them when it has the new hello). Both are
scenarios, with a client that kills the shard and starts another, and
both were done on two real nodes under the real supervisor. With a new
generation: the old members are on neither side and a new join is on
both, also when the peer takes frames of the old generation after the
new hello, or acknowledges the old stream to the new shard (276 834
states, exhaustive). One run on the unmodified code does not end as the
law says with anti-entropy held: a join made at once after the restart
is sent before the new shard's hello and dropped by a peer that still
has the old generation's authority; the next anti-entropy turn brings
it (step 94's early join again; two real nodes show the delay). With
`:erlang.send_nosuspend/3` answering `false` once, the peer has a prefix
and acknowledges no more, asks for what is missing when a later frame
shows the gap, and has everything once after one anti-entropy turn; with
a journal of one record the code's snapshot is sent in place of the
record that is gone. Four copies with one change each (no purge of the
old generation, a stream of any generation taken, no monitors after a
start, a record taken over a gap) are found, each by one of the laws.

Step 93: `:ets.update_counter/3,4`, `delete_all_objects/1`,
`safe_fixtable/2`, `next/2` and `prev/2`, which group needed, compared
with the BEAM; the searches of step 90 run on them.

## Highlander (step 92)

Highlander (e35ad71), unmodified, on two nodes. Connected, a stopped
owner, and a partition that heals with a child that has no name: one
child at the end, exhaustively. With a child that has a `:global` name
of its own the checker finds an end with no child and no Highlander
after a heal, and a crash of the Highlander that takes over from a
killed owner; with no name a killed owner gives two children at once.
Two real nodes show all three (`docs/upstream_repro/highlander/`).

Two things in the model's name server were wrong and showed here: a
registration could be answered before the server had dropped the name
of a process that had ended, and could come in between the resolutions
of two names after a reconnection. A registration now waits for both.

## Three nodes (step 96)

`nodes:` takes three nodes. The connection is no longer one boolean:
every two nodes have a link that is there or not (`sys.conn`, a set of
links), and a link that is being made (`sys.connecting`).
`Node.disconnect/1` and `Node.connect/1` take and make the link
between the caller's node and the node named and no other, so a
partition need not be transitive: a - b and b - c with no a - c.
`links:` says which links there are at the start, `auto_connect:
false` that none is made by a send, a monitor or a link.

What three real nodes do was looked at first (three `:peer` nodes, OTP
28):

  * By default the nodes connect transitively: a connects to b, b to
    c, and right after a has `[b]`; 1.5 s later every node has both
    others.
  * By default a partition that is not transitive does not last. a
    disconnects c: within 100 ms `:global` on b has disconnected c and
    a "in order to prevent overlapping partitions"
    (`prevent_overlapping_partitions`, the default since OTP 25), and
    the three nodes are three partitions. Nothing connects them again
    by itself.
  * With `-connect_all false` neither happens: a - b and b - c stay
    a - b and b - c, a disconnect of a - c leaves b's two links alone,
    and b's subscriber of `monitor_nodes` is told nothing. A message
    from a to c makes the link again. A name registered with `:global`
    on a is then not known on b.
  * With `-kernel dist_auto_connect never` as well, what a sends to c
    (to the pid, to `{name, node}`) is lost, a monitor ends with
    `:noconnection`, a link with an exit of `:noconnection`,
    `Node.monitor/2` with `{:nodedown, c}`; `Node.connect/1` from
    either side makes the link.

The model has the nodes of `-connect_all false`, which is how a
partition that is not transitive is held on real nodes
(`GlaPlus.ThreeNodes` starts them so, with `dist_auto_connect never`
for `auto_connect: false`). It does not have what `:global` does to
the connections of three nodes, and so `:global` (names, locks,
`trans`, a server started under a global name) stops the check on
three nodes, and with `auto_connect: false` on two. An exit signal to
a process of another node and a call to one stop it as before.

For three nodes the model has: `Node.list/0` (in the order of the
terms; the BEAM's order is not specified), `Node.connect/1`,
`Node.disconnect/1`, a send to a pid or to `{name, node}`,
`:net_kernel.monitor_nodes/1` (the subscribers of the two nodes of a
link are told, the third node's are not), monitors and, new also for
two nodes, links to a process of another node (`:noconnection` for
those over the link that goes, `:noproc` for a link to a process that
is gone; not with `async_signals`) and `Node.monitor/2`
(`:erlang.monitor_node/2`: one `{:nodedown, node}`). `:pg`: a scope has
its own members and those of the scopes of the nodes it has a link
to; it does not pass on what it knows of a third node's.

A partition is made by a client of the scenario that calls
`Node.disconnect/1`: on a node of the link, it takes that link at any
moment of the others' runs. `view.links` has the links that are there,
`view.connected` is true while all are.

Step 96, fifteen programs in the model and on three real nodes, three
times each; all have one outcome in the model and the nodes show it:
messages around a ring; `Node.list/0` with all links and with two; the
link a - c taken by a and made again by a, by c, or by a message, with
b told nothing; b leaving both others and coming back to one and then
the other, in either order; with no a - c link and none made, a
message lost and b relaying, and a monitor, a link, a node monitor and
a name over the missing link; a link going with monitors, links and
node monitors over it and over another; a link to a process that is
gone; a linked process that does not trap exits; `:pg` with a scope on
every node, across a cut and with no a - c link.

The two-node checks have the states they had. 71 checks of steps 81 to
94 were run before and after with the states counted: 67 have the same
numbers generated and distinct (`two_nodes_beam_pg_reconnect` 11075
and 2728, `oban_peer_heal` 71986 and 17680, `node_news_told` 994 and
158, and the others), and so have two of the slow searches of step 94
(533669 and 95880, 347601 and 65423). Four of
Highlander's end with a counterexample that four workers find, at a
count that differs from run to run; with one worker they have the
same numbers before and after. Of the three-node checks the largest are the two with `:pg`
(146464 and 41216 distinct states: three scopes that tell each other,
and clients that poll); the others have between 27 and 1198.
`GLA_STATES=file` writes the counts of every check to a file.

Not compared with real nodes: the order of `Node.list/0` and of the
members of a `:pg` group that are on different nodes (the tests sort);
`Node.monitor/2` and a link over a link that is being made; a second
`Node.monitor(node, true)` of one process and `monitor_nodes/1`
together with `Node.monitor/2` stop the check. As on two nodes, a
death and its `DOWN` and `EXIT` on another node are one moment without
`async_signals`, and a message sent to a node that has just taken the
link (and has not noticed on the BEAM) makes the link and arrives,
where a real node can still lose it.

Not there: a node that stops and starts again under its name (it is
since step 99, below).

## An integer literal beyond TLC's integers (step 100)

TLC's integers are 32 bits, and a module with a larger literal in it was
not read at all, reached or not (`@max_frame_counter`, 2^64 - 1, of
group's snapshot.ex: step 97 runs a copy with another number). Such a
literal is now written as a stop: code that does not evaluate it is
checked as before, and a check that evaluates it ends as inconclusive
(`test/step100_big_literal_test.exs`). Arithmetic on such numbers is
still not there: step 97's snapshot scenario compares against the
constant, and keeps its patched copy.

## Group on three nodes (step 98)

A shard of the unmodified `Group.Replica` on each of three nodes
(test/step98_group_three_nodes_test.exs; its @moduledoc has the laws
and the numbers). The shards and what is replaced are step 94's. A
client on each node starts its shard, asks it and reads it; a law is
what the three clients answered, the whole of it, for every run that
ends. Every pass below is exhaustive within its bounds: a mailbox of
8, the anti-entropy timer held, the clock `:quiet`, and the clients'
steps 100 ms apart or more, so that no two requests are made at the
same moment.

Three shards that start and find each other at once are 144 122
states before anything is asked. So the shards start one after the
other, each with one link to a node whose shard runs (895 states for
a - b and b - c), and a - c is made by `Node.connect/1` (11 411).
With the links made by `Node.connect/1` one after the other, where
both shards hear `nodeup` and both ask, one link is 10 035 states,
two are 41 610 and three 134 445: each such handshake about triples
what follows. The reason was not looked for (the guess: it ends in
several states that no client can tell apart).

What the code does, each with one outcome in the model, which three
real nodes showed (`GlaPlus.ThreeNodes`, the steps of the scenario
done through Group's public functions, one run each):

  * All linked: a join and a leave are read on all three. A link that
    goes takes the members of the node at its other end and no
    others.
  * One node leaves both others and comes back to one and then the
    other: back with a, node b has a's member and not c's, and c does
    not have b's, though a has all three. Nothing is passed on by a
    third node. With the second link all have all.
  * With a - b and b - c and no a - c link (`auto_connect: false`):
    of the members of a and c, a has its own, c its own, b both. "k"
    registered by a and by c: a names itself, c names itself, b has
    both claims and names c (the later time), and nobody is sent the
    exit signal, for as long as there is no a - c link. When it is
    made a is sent the signal and all name c.
  * "k" registered on three nodes that are apart, then a - b, b - c,
    a - c: after b - c the key is c's on b and c, and a has no claim
    at all and names nobody (its own lost to b's, which b took back
    when it lost to c's, which does not come to a). After a - c all
    name c. With equal times and a's client the greatest pid, a keeps
    the key (model only).

A node that names nobody, or another owner than its neighbour, while
two of three nodes have no link is what the design gives (no leader,
no relays), not a fault found; real nodes with the default
`connect_all` do not stay in such a partition (step 96).

One thing found that is not that. In the run with equal times the law
said that after b - c node b has a's claim and c's. It has a's only:
c took its own back, though c has no link to a and b's registration
was gone already. What c is sent of b is b's journal, the registration
and then its withdrawal, and the registration is decided against c's
when it is applied. Made small (the scenario `withdrawn`, 35 542
states, one outcome):
a registers "k"; b registers it later and unregisters it; then the
nodes get their link. a's client is sent the exit signal
`{:group_registry_conflict, "k", meta}` for a registration that is no
more, a's claim is gone, and "k" is nobody's on both nodes. Two nodes
are enough. Real nodes do the same
(docs/upstream_repro/group/withdrawn_registration.exs, with nothing of
this project: also when the later registrant is killed instead of
unregistering; not when the registration that ended is the earlier
one). Whether that is meant is the maintainers' to say; nothing was
filed.

Copies with one change: a node that goes takes every other node's
members (found by the law of b - c going with a's member on b; on
two nodes this copy does what the code does, and step 94's scenario
of a member across a partition passes for it); one node decides equal
times the other way; a join that no shard keeps.

The largest searches: the three registrations apart, 607 336 distinct
states of 3 600 062, 15 minutes; one node leaving both others,
390 170 of 1 899 346, 7 minutes. The default set (found, two without
an a - c link, `withdrawn`, the first mutant, the ten runs on real
nodes) takes about five minutes.

Did not fit: all three registering "k" at the same moment with every
link (no end in 23 minutes). Not checked: three shards that start or
meet at once, requests on two nodes at the same moment, a turn of
anti-entropy, a member that dies, and what step 94 lists. On the real
nodes the anti-entropy interval is five minutes, so that no turn is
in a run; `-connect_all false` and `dist_auto_connect never` change
nothing Group does itself (it uses `monitor_nodes`, `Node.list/0` and
sends with `:noconnect`, not `:global`), they keep the partition.

## A node that starts again (step 99)

A node of `nodes:` can stop and start again under its name. A process
of another node asks for it:

    :ok = GlaPlus.Node.stop(node(bob))
    :ok = GlaPlus.Node.start(node(bob))

and the scenario says what the node has when it starts again:

    restart: [b: [bob2: {Mod, :fun, [{:pid, :alice}]}]]

processes written like clients, an entry for each start (a node that
starts twice has two entries for its name).

What real nodes do was looked at first (three `:peer` nodes with
`-connect_all false`, OTP 28; b is stopped with `:peer.stop/1`, which
halts it, and started again with `:peer.start/1` and the same name):

  * The stop: on a, a monitor of a pid of b and a monitor of
    `{name, b}` end with `:noconnection`, a link with an exit of
    `:noconnection` (also a link that a process of b made), the
    subscriber of `monitor_nodes` and `Node.monitor/2` are told
    `{:nodedown, b}`; c is told too. `Node.list/0` is without b, and
    a's `:pg` scope has no member of b. `terminate/2` of a server of b
    that traps exits does not run.
  * While b is down: a send to a pid of b and to `{name, b}` returns
    and is lost, a new monitor and a new link end with `:noconnection`
    at once, `Node.monitor/2` says `nodedown`, `Node.connect/1` is
    `false`; the subscriber of `monitor_nodes` is told nothing more.
  * After the start nothing is connected and nobody is told: a has no
    b in `Node.list/0`, b has nobody. The first send from a (to the
    name nobody has yet, or to an old pid) makes the link, a is told
    `nodeup`, and the message is lost. c still has no link to b.
  * The old pids: a monitor says `:noproc`, a link gives an exit of
    `:noproc`, a message goes nowhere. A new process can print like
    an old one (`#PID<20077.101.0>` was the old server and is a new
    process) and is not equal to it; `node/1` of both is b.
  * `{name, b}` reaches the new process once it has registered; a
    scope of `:pg` started on the new b and joined there shows on a.
    A pid of a that the old b had is good on the new b.
  * b stopped while a and b have no link (a took it): a is told
    nothing, c is told `nodedown`; `Node.connect/1` from a to the new
    b is `true` and a is told `nodeup`.

(A script of `:peer` calls printed these, once; it is not in the
repository. The tests of the step compare them again.)

The model does that. `GlaPlus.Node.stop/1`: the caller waits; then, in
one step, every link of the node goes with what a lost link means for
the other nodes (`:noconnection` for monitors and links, `nodedown`
for the subscribers of the nodes it was connected to and for node
monitors); its processes end with nothing sent by them (the view has
`{:exit, :"$nodedown"}` for one that had not returned; that is no
crash); its names, ETS tables, persistent terms, timers, aliases,
`:pg` scopes and memberships, node monitors and subscriptions are
gone; what was on its way to it is lost, and the messages on their way
from it too. While it is down no link to it is made, also with
`auto_connect: true`. `GlaPlus.Node.start/1`: the processes of the
next entry of `restart:` are there, new processes with pids of their
own; the pids of the old ones stay the pids of processes that are
gone. No link comes back by itself: the existing dial or
`Node.connect/1` makes it.

On real nodes `GlaPlus.Node` asks a harness that owns the nodes
(`GlaPlus.NodeRestarts`, used by `GlaPlus.TwoNodes` and
`GlaPlus.ThreeNodes`: it polls the nodes for requests, stops a `:peer`
node and starts one with the same name).

Step 99, model against real nodes, three times each; one outcome in
the model and the nodes show it: a monitor, a monitor of a name, a
link and a node monitor over the stop, and the node seen while it is
down; `monitor_nodes` over a stop and a start, the link made by the
new process's first message; a server under a name asked before and
after, with the old pid; `:pg` members gone and back; a node that
stops and starts twice, with a table, a persistent term, two names, a
process and a server gone each time; and on three nodes: a client
whose request the stop takes and who asks the new server, every node
told of the stop and a link made by `Node.connect/1`, and a restart
while a and b are apart. A node stopped at any moment of a request has
two outcomes for the client (answered, `:noconnection`), and the nodes
show one of them. A client that keeps the first pid is found (the law
"it is answered" fails; the trace has the stop, the start, the new
registration and the message to the old pid), and three nodes say
`:no_answer` too.

The model found a fault in the first version of one of these programs:
the server told the client and the operator to go, the operator
stopped the node, and the message to the client, still on its way,
was lost with it.

Not modelled, and the check stops there: a process that stops its own
node; a node started more often than `restart:` has entries;
`:global` (names or locks held when a node stops, any use after one
has); `async_signals`; `lifecycle`. A stop is a halt: a shutdown in
which applications stop and `terminate/2` runs is not there. A stop
happens only where a process of the scenario asks for it; a stop at
any moment is a process that asks at any moment (there is no budget of
faults the checker places by itself).

Simplifications: as on two nodes, a death and its `DOWN` on another
node are one moment, so the stop waits for a death's signals; a
message on its way from the node when it stops is lost or has arrived
before, never arrives after; `{:pid, name}` of a process of `restart:`
cannot be given to another process (nobody has that pid before the
node starts).

Unused it costs nothing in states. The 87 checks of the tests of steps
81, 83, 87, 89, 91, 92 (with one worker) and 96 were run before and
after with the states counted (`GLA_STATES`): every one has the same
result and the same numbers generated and distinct
(`two_nodes_beam_pg_reconnect` 11075 and 2728, `oban_peer_heal` 71986
and 17680, `node_news_told` 994 and 158, `three_nodes_pg` 749063 and
146464, and the others). The checks of step 99 have between 52 and
776 distinct states.

Not compared with real nodes: a `:pg` member seen from a third node
across the restart; timers of the stopped node; a node that stops
while a link to it is being made.

## Group and a node that starts again (step 101)

The unmodified `Group.Replica` (054b6cc) with a shard on each node,
and a node that stops and starts again under its name
(test/step101_group_node_restart_test.exs; its @moduledoc has the laws
and the numbers). The shards and what is replaced are step 97's. A
client on each node starts its shard, asks it and reads it; a's client
stops b and starts it (`GlaPlus.Node`, step 99); the client of the
node that has started again starts a shard as the first did, and a
client makes the link (`Node.connect/1`). A law is the whole of what
the clients answered, for every run that ends. Every pass is
exhaustive within its bounds unless it says otherwise: a mailbox of 8,
the anti-entropy timer held, the clock `:quiet`, the clients' steps
100 ms apart or more, and the stop a halt.

No fault was found in Group.

What a node that starts again is for Group: new tables and a new
generation, `{System.unique_integer([:monotonic, :positive]),
make_ref()}`. The integer starts again with the VM (two real nodes: 2
before and 2 after), so the new generation is not "newer" than the
old one for the code, which compares the integers
(`generation_newer?/2`). What keeps the two apart is `nodedown`: a
shard that is told purges the node's rows, claims and cursors and
deletes its generation (replica.ex:1348), and a node is told
`nodedown` before `nodeup` for the same name. The scenarios have the
integers 1 and 1.

What the code does, each with one outcome in the model unless it says
otherwise, and real nodes showed it (`GlaPlus.TwoNodes` and
`GlaPlus.ThreeNodes` with `restart:`, the steps of the scenario done
through Group's public functions, one run each):

  * b stops: a has its own member only, the count is right, "k" (b's)
    has no owner and no claim, a's shard has no peer and no generation
    of b. A process that monitors the group is sent `:left` and
    `:unregistered` with the reason `:nodedown` (real nodes only).
    Stopped at any moment of a join of b's client: answered or not,
    and never on a (model only).
  * b starts again: the new shard has nothing; with the link a's
    member is on the new b and nothing of the old b is anywhere; a
    join on the new b is on both.
  * The authority of the old incarnation (step 97's question) is not
    in the way: it is deleted with `nodedown`. A join made at the
    moment the link comes back to a shard that runs is on a (one
    outcome). A join can still be late, as on a first start: when the
    link is there before Group starts on the node, the new shard asks
    a's, and a join made at that moment is in heads that a's shard
    has before the new shard's hello and drops (two outcomes: on a,
    or not; with one anti-entropy turn of each shard it is on a).
    That is step 94's early join. The real nodes showed the outcome
    with the join on a.
  * Registrations: "k" was the old b's; a process of the new b
    registers it before there is a link, and both nodes name it; or a
    registers it, with a time earlier than the old b's registration,
    and keeps it on both nodes. Nobody is sent a signal. The same
    when the two had registered while apart and b stops before the
    link is made: a keeps "k" (with no stop the later time would
    keep it, and a would be sent the signal).
  * Records of the old incarnation (step 98's question): the journal
    of the old b is gone with its tables, and nothing of it is
    replayed. A record of it can still be in a mailbox: a's shard is
    busy while b's client joins, b stops and starts and the link is
    made. When it goes on it takes the news of the node, and what the
    new shard has sent by then, before the old record (its priority
    turn), and the record is dropped: the old member is on neither
    node. With a registration of "k" by the old b, with the later
    time, behind a request of a process of a to register "k": a's
    process is answered :ok, keeps "k" on both nodes and is sent
    nothing.
  * b stops while a and b have no link, starts, and the link is made:
    as with a link.
  * Three nodes, b stops and starts: with every link, a and c keep
    each other's member, the new b has a's with its first link and
    c's with the second, and its join is on all. With no a - c link
    (`auto_connect: false`), a and c have their own member while b is
    gone and the new b has both.

Copies with one change. A shard that is told `nodedown` keeps the
node's rows: found by the stop (and step 94's law of a member across
a partition would find it too). A shard that is told `nodedown` keeps
the node's generation: found by the restart, where a's shard takes
the new shard's hello for a stale one and never has it as its peer;
not found by a partition (the same outcome and the same number of
states as the code), not by the scenarios of steps 94, 97 and 98 that
were run against it (seven, among them step 94's partitions, step 97's "settled" and step 98's `link_goes`; all passed with the code's numbers of states), and not when the new generation has the
integer 2. So this copy is found only by a node that starts again
with the integer a new VM gives it. Step 97's copy that takes a
stream of any generation is found by the shard that was busy, with
the join and with the registration (there the request of a's process
is answered `{:error, :taken}` and a names the old b for "k").

The largest searches: 349 486 distinct states and 1 898 732 generated (the registration behind the busy shard, 555 s of TLC), 255 233 (three nodes with every link, 575 s), 232 714 (the join at the moment of the link, 321 s). The default set (six searches, two
copies, fourteen runs on real nodes) took 306 s.

Did not fit: b's join, the stop, the start and the link all at one
moment, with a's shard behind by the scheduler's choice alone (no end
in 23 minutes). The scenario with the busy shard is that run with
the order given.

Not checked: leases (a peer that is gone is purged by `nodedown`
only), a shard of a that is started again while b is away (it is not
told `nodedown`), a shutdown in which applications stop, a node that
stops twice, anti-entropy turns after a restart except in one search,
and what steps 94 and 98 list. On the real nodes the registrations
have the times of the nodes' clocks, so a's registration is the later
one where the model has it the earlier one (the harder case is the
model's). Nothing in the kernel or in `lib/` was changed.

## Two claims about Group, checked (step 102)

A reviewer made two claims about Group (054b6cc) that nobody had run.
Both were run on real nodes first (`:peer`, OTP 28, Elixir 1.21.0-rc.0,
nothing of this project), then read against the source. Both held, the
second one with a bound the claim left open. Whether either is a bug
is for the maintainers; what is written here is what was seen.

### A registration that was taken back: journal or snapshot

Known from step 98 (docs/upstream_repro/group/withdrawn_registration.exs):
while two nodes are apart the left registers "k", the right registers
it later and unregisters; with the link the left process is sent
`{:group_registry_conflict, "k", meta}` and nobody has "k".

The claim: when the right node repairs the left by a snapshot instead
of its journal, the left process keeps "k" and is sent nothing, so
operations that have nothing to do with "k" decide. It held, 3 of 3
runs of the script in its GitHub form, cases 4 to 6:

  * `replicated_oplog_max_entries: 2` on both nodes (the option is the
    README's; the default is 65_536), the steps of case 1: the left
    process is sent the signal, nobody has "k". The left shard applied
    2 journal records.
  * the same, and then another process of the right node joins and
    leaves the group "other": the left process keeps "k" on both nodes
    and is sent nothing. The left shard applied a snapshot.
  * the same steps with the default journal: the signal again (4
    journal records).

Which way the left node was repaired is a call trace on the left node
of `Group.Replica.apply_received_replica_records/3` and
`commit_snapshot_transfer/5`, printed by the script: seen, not
inferred. Why a snapshot is sent is read from the source
(`replica_repair/4`, replica.ex:5068: a peer whose next record is
below the floor of the journal) and the README.

One thing in the claim was not what decides: it said
`replicated_oplog_max_entries: 1` and two more operations. With 1 the
snapshot is sent without them (the journal keeps the unregister only,
and the left process keeps "k"); with 4 the two operations fit and the
journal is replayed. The pair that differs in the two operations only
is 2 with and without them, and that is what the script has. (A
scratch run with 1, 2 and 4, with and without, once each.)

Not in a model: the scenarios of steps 94 to 101 replace the snapshot
functions by ones that raise (`Fix.GroupPrune`), a journal is never
pruned there.

### A shard started again while the other node's VM restarts

The claim: only the shards are told of nodes; if the left shard ends
with the `nodedown` of right unread and its supervisor starts another,
that one finds right's rows and generation in the tables; a new VM
under right's name has a generation with the same integer; the left
shard takes its hello for a stale one, and left shows the old member
and registration and not the new ones for the lease timeout, 15 s, or
longer.

It held, and "or longer" did not show.
docs/upstream_repro/group/shard_restart_while_peer_restarts.exs, 3 of
3 runs in its GitHub form (and 3 more of cases 1 to 4 before case 5
was added):

  1. right stops and starts, the left shard untouched: both agree 51
     to 61 ms after the link.
  2. right stops, then the left shard is killed and started again by
     its supervisor (it had been told): the same.
  3. the left shard is suspended, right stops, the shard is killed with
     the `nodedown` in its mailbox: while it is connected to the new VM
     left has {members [:left, :right_old], "k" is :right_old's} and
     right has {[:right_new], :right_new}; the generation left has of
     right is 2 and right's own is 2. Read 1 s and 10 s after the link.
     Both have {[:left, :right_new], :right_new} from 15.0 to 15.1 s
     after the left shard started (11.6 to 14.5 s after the link), in
     every run, with nothing done from outside.
  4. as 3 with `replicated_peer_lease_timeout: 4_000`: 4.0 to 4.1 s
     after the left shard started.
  5. as 3, and the new VM makes 100 unique integers before Group
     starts (its generation has 102): both agree 51 ms after the link.

So it lasts the lease timeout, counted from the start of the left
shard, and heals by itself. 5 says that the integer is what decides.
The rest of "why" is read from the source, not traced: replica.ex:367
(`monitor_nodes` in the shard's `init/1`; `Group.PeerReconnect`
subscribes too, peer_reconnect.ex:44, and purges nothing), :418 to
:446 (a shard that starts gives every peer in the tables a lease from
that moment, and its comment says that peers which are gone are purged
when it ends), :573 (`stale_generation?`), :3885
(`expire_stale_replica_peers/1`), wire_protocol.ex:8 (the comment that
distribution supplies `nodedown` before a restarted VM can install a
new authority: true for a shard that is there to be told).

Beyond the claim: in the window the right node has not the left
node's member either. And how the shard gets there in the script is a
suspension; it stands for a shard that ends for a reason of its own
with the `nodedown` unread. A shard killed without it, at the moment
right stops, was not tried: the supervisor's new shard is there in
less time than the stop takes. Not run: a right node that comes back
after the lease has ended.

In the model (test/step102_group_shard_node_restart_test.exs; its
@moduledoc has the steps and the numbers): step 101's scenario with
step 97's shard that is started again with the tables of the first,
the integers 1 and 1. One outcome each, and two real nodes showed it
(`GlaPlus.TwoNodes`, a's shard suspended and killed there, a lease of
ten minutes):

  * `shard_told` (b stops, then a's shard is lost and started):
    nothing of the old b on a; with the link both have a's member and
    b2's and "k" is b2's. 29 669 distinct states, 91 s of TLC.
  * `shard_not_told` (a's shard is lost, b stops, a shard is started):
    500 ms after the link a has the old b as a member and as the owner
    of "k", no peer, and the old generation; b2 has its own member and
    registration only (and a's shard as its peer); no signal.
    5 549 distinct states, 23 s.
  * the same with the integers 1 and 2 (model only): as `shard_told`
    after the link. 29 657, 99 s.

The model had this the first time it ran; the law written before it
had one thing wrong (it said b2's shard has no peer; it has a's), and
the real nodes said the same as the model.

Where the model stops: time. In these scenarios
`System.monotonic_time/1` is 0, the anti-entropy timer is held and
`expire_stale_replica_peers/1` is replaced by nothing (step 94's
bounds), so no lease ends and the model's answer to "how long" is "for
ever". The real nodes say 15 s. A fourth scenario moves time by hand
(`shard_not_told_lease`, `:slow`, model only): a step that is one turn
of a shard's anti-entropy timer with the shard's clock set, and the
code's own `expire_stale_replica_peers/1` and `expire_replica_peer/2`.
After a turn of a's shard with its clock 16 s on, one of b2's and one
more of a's: both have a's member and b2's, "k" is b2's, each has the
other as its peer. One outcome, 23 959 distinct states, 66 s. That is one order of
turns and one value of the clock, not a search over when timers fire,
and it does not say "15 s": the number is the real nodes'.

Also not as on a real node: a shard of the model is gone between the
two steps (200 ms) where a supervisor starts another at once; there is
no supervisor and no `Group.Replica.Data` process (the tables have an
heir, step 97). The searches pass and are not exhaustive by the
checker's account (tables that changed hands count as shared). Nothing
in the kernel or in `lib/` was changed.

### Two small things in step 101

The helper of step 101 collected what the clients answered for every
scenario, and a counterexample is then followed by a second search
for the outcomes. The four tests of copies assert the verdict and the
property only: they run with `observe: false` now. The slow one
(`held_registers` against the copy that takes a stream of any
generation): recorded at 1 289 s for the two searches, of the
1 400 s a search is given. Run again before the change, on a machine
that three other agents were using: the first search 1 183 s (19 min
43 s by TLC's own account), and the second was ended by the test's
limit of 1 500 s, so the test failed. After the change, one search:
894 s of TLC, the test 903 s, passed (421 472 distinct states both
times). The two runs were under loads that were not the same, so the
difference between 1 183 and 894 is not the change's; what the change
takes away is the second search. The other slow one (`held` against
the same copy): 58 s, recorded 74 s with the second search.

The registrations on real nodes: `apart_registers` has a registering
400 ms before b now (it was b first), so a's registration is the
earlier one on the real nodes as in the model; the model's numbers for
it are the same as before (30 712 distinct, 157 307 generated), and the real nodes showed its outcome. In
`registers_on_a` and `held_registers` a's registration comes after b's
by what the scenario is (after b has stopped; behind a shard that is
busy), so on real clocks it is the later one, and only a node whose
clock is behind would have the model's order. The harness does not
set a node's clock; those two stay as they were.

## Two published issues of Group as a test of the checker (step 104)

Until here the checker was judged by what it found itself and by
copies with one change written for it. Two issues of
phoenixframework/group describe faults that other people found, by
deterministic simulation with another tool, on main at 08b5a5d:
https://github.com/phoenixframework/group/issues/32 and
https://github.com/phoenixframework/group/issues/33. Both are open,
and the code they are about is the same at 054b6cc, the checkout of
the other steps (test/step104_group_published_issues_test.exs; its
@moduledoc has the scenarios, what is replaced and the numbers).
Nothing was filed or commented.

Issue 32. Shard 0 takes a peer's `replica_cluster_open` with two
requests to `Group.Replica.Data`: one records the peer's epochs and
revision, the other adds the peer to the nodes the named cluster is
sent to. A shard killed between them leaves Data's tables with the
first only, and the shard that is started in its place finds the
peer's revision exact and never sends the cluster's records to the
peer.

The model as it was could not show it, and the reason is one stub. A
request to Data is a `GenServer.call/3`; since step 90 the shard of a
scenario does the request itself, because it owns the tables; an ETS
operation of a table's owner is no step; so the two requests, and all
of the callback up to its next send, were one step, and no kill came
between them. With the answer of Data a step of its own (a fixture,
no change of the kernel) the model shows it:

  * Two nodes, both connect "blue", the left shard is killed by
    another process at any moment after the right node's connect has
    answered, a shard is started with the tables (step 97's restart),
    the left client joins in "blue" and reads both shards. The law
    "both have the member and both route "blue" to both nodes" is
    false. In TLC's run the left shard takes the
    `replica_cluster_open`, has Data's answer to
    `put_remote_cluster_epochs` and is dead; the new shard's probe is
    answered with a hello of the revision it has already; the left
    shard has the member and routes "blue" to its own node, the right
    one routes to both and has no member. 393 019
    distinct states (1 974 933 generated), depth 280, 723 s of TLC
    beside other searches.
  * The same search with the law "that, or the issue's outcome"
    passes with two outcomes. 393 186 distinct states, 604 s.
  * The control: the same search with the two requests in one step,
    as steps 94 to 101 had them, passes with the one outcome.
    159 384 distinct states, 286 s. (Both passes are
    "not exhaustive" by the checker's account, as in step 97:
    tables that changed hands count as shared.)

Two real nodes with Group under its own supervisors, in a copy that
stops shard 0 once between the two requests and has it killed there:
after the restart the left node's `Group.nodes(:g, "blue")` is its
own node only; a join on the left node is not on the right one and
stays away over three anti-entropy turns; a join on the right node is
on both. The model's observable. (A first copy used
`Process.exit(self(), :kill)` at that place and showed nothing: the
shard got as far as the second request before it ended. The trace of
Data's mailbox said so.)

Not done in the model: anti-entropy turns after the restart (read
from the source: heads go to the nodes of `Data.cluster_nodes/2` for
a named cluster, replica.ex:4111, and an identical hello installs
nothing, replica.ex:596; the real nodes had three turns). A scenario
in which the shard waits at exactly that request and is killed there
did not end in 20 minutes on a busy machine, and was dropped: the
search over every moment is the stronger one. The first form of that
search, with the kill at a time and the answer of Data a step for
both shards, did not end in 1300 s either; the kill after the
connect's answer and the step for the shard that can be killed are
what made it fit.

Issue 33. A shard's lease of a peer ends (heartbeats missed); it
purges the peer's rows and probes with a new epoch. If a
`Group.connect/2` on its node has just made a new revision and the
shard's anti-entropy turn comes before its `cluster_connect` request,
the probe carries a revision the peer does not have: the peer answers
"not ready" and sends no heads, is made ready by the
`replica_cluster_open` behind the probe, answers "ready" to the
repeated probe of the same epoch, a duplicate, and sends no heads
then either.

Read from the source and then shown on real nodes: two nodes are
enough, one shard a node is not. With one shard the lane that expires
is the node's last, the node is retired, the `replica_cluster_open`
has nobody to go to, and the peer learns the revision from the hello,
whose install sends the heads. Two real nodes (a copy in which a
shard sends no heartbeat while told so; the left shard 0 suspended
over the end of the lease and the call of `Group.connect/2`): with
two shards and the issue's sequence the peer's member is gone from
the left node and stays gone for eight anti-entropy turns and more
than a lease, the discovery being over; a later join in the same
stream brings both. With two shards and no connect, and with one
shard and the whole sequence, the member is back with the probe.

The model has one shard a node and a clock of 0 for the leases. What
a fixture can give was given: the time a shard is told, the code's
own `expire_replica_peer/2`, a row that stands for a second shard's
lane, and the anti-entropy turn called between the two halves of the
connect. With the row, the
law "the peer's member is on the left node at the end" is false, and
TLC's run is the issue's: the probe of epoch 1 with revision 1 is
answered "not ready", the `replica_cluster_open` arrives, the
repeated probe is answered "ready", no heads are sent, the discovery
is over, the left shard has no member (39 745 distinct states, 80 s
for the law). Without the row, one lane, the law holds (27 279
distinct states, 51 s; the timers are started again, so not
exhaustive). That is the translated code doing what the issue says
once the row is there. It is not a model of two shards: the row is
written by the fixture and nothing of a second shard runs, the
interleaving of the connect's two halves is one fixed order, and a
first form with the connect and the timer racing did not end in
1300 s.

What the two say about the checker. Both faults are in the code that
was translated, and neither had been seen in steps 90 to 101. The
first was out of reach by one stub's granularity and is found once a
request to Data is a step; nothing in a pass of the earlier steps
said that a kill between two requests was not among the runs, beyond
"Not checked: a shard that ends in the middle of a write" in step
97's notes. The second needs two shards on a node, which every Group
step lists as not checked, and a clock; the model shows it only with
the second shard's row put there by hand. In both cases the limit was written down
and its weight was not known until somebody else's finding fell in
it. Passes here are bounded checks as before.

## Integers that are unique on one node (step 103)

`:erlang.unique_integer/0,1` (`System.unique_integer`) was one counter
for the whole model, and a node that stopped did not set it back: an
integer made later was greater, whichever node made it. On the BEAM
the integers are unique in one VM and no more.

What real nodes do was looked at first (two `:peer` nodes, OTP 28, one
stopped and started again under its name; a script of `:peer` and
`:erpc` calls printed it, twice; the tests of the step compare the
relations again):

  * `[:monotonic]` and `[:positive, :monotonic]` are one counter of the
    VM: -576460752303423486, ...85, ...84 and 9, 10, 11, strictly
    increasing in the order of the calls, whatever process calls. Both
    nodes gave the same numbers, and the node that started again gave
    again the numbers it gave before.
  * `[]` and `[:positive]` go in steps of 64 and by scheduler:
    2754, 2818, 2882 on one node and 2765, 2829, 2893 on the other, in
    another run 2695, ... and 2757, ...; without `:positive` they are
    negative. The node that started again gave other numbers in one
    run and the very same in the other. Nothing but "no two calls in
    one VM give the same" is promised for them.
  * A reference and a pid of the node that started again are not equal
    to those of the node before (the pids print the same).

The model: every node has its counter, `unique_integer` is 1, 2, 3, ...
in the order of the calls on the caller's node since that node
started, for all four forms, and a stop of the node (`GlaPlus.Node`,
step 99) sets its counter back. So an integer of one node can be equal
to an integer of another node, or to one the node made before it
stopped, and it is not greater because it was made later. References
and pids were distinct already (a reference has its process in it, and
a process that has ended is never used again).

What that promises: a program that takes the integers of two nodes, or
of a node before and after a stop, for distinct or for ordered is run
with integers that are equal and not ordered. What it does not: the
numbers are not the BEAM's (a VM has made some before any code of the
program runs, so a first integer is 9 there and 1 here); the integers
without `:monotonic` come in the order of the calls and positive,
where the BEAM promises no order and gives negative ones without
`:positive`, so a program that wrongly relies on their order, or on
their sign, is not found; a monotonic and a non-monotonic integer of
one node are never equal here and can be on the BEAM. One node is as
it was.

Step 103 (test/step103_node_identity_test.exs), in the model and on
two real nodes three times each, one outcome: two nodes, where what
the second makes later is not greater than what the first made
before; a node that starts again, whose first integer is not greater
than the last one before, with a new pid and a new reference; a
process that takes a server's hello for a stale one unless its integer
is greater than the one it has, which is found by a node that starts
again (the law "it has the new server as its peer" fails, and the real
nodes say `:stale` too), and one that forgets the integer with
`nodedown`, which passes. With the old counter the first three had
another outcome than the real nodes.

Group's `WireProtocol.new_generation/0` is such an integer. Step 101
gives its shards their integers by hand (1 and 1); with this the code's
own call would give the old b and the new b the same integer too, as
on the real nodes.

Run with the code's own call (step 101, `generation: :own`, the stub of
`new_generation/0` taken out): `again` passes with its one outcome
(the old b and the new b have the same integer without anyone saying
so), and the copy that keeps a node's generation after `nodedown` is
found by it (20 477 generated, 5 437 distinct, 20 s).

A law that calls a helper written as process code. A law (`finally:`,
`invariants:`, `observe:`) is compiled like a callback and its value is
read from the operator. Three kinds of helper are written as process
code of their own and called through a return frame: a function with
steps that is not small, a loop with steps called from a place that is
not a last call (step 95), and a function of a library given a closure
with steps. "With steps" is a property of the text: a `send` on a path
the law never takes is enough (a function a program and its law share).
Nobody took the return for a law, so the value of the helper was read
as the value of the law: `observe:` gave the helper's value (3 where
the function returns a tuple of five), a law was reported as "returned
3, which is not true or false", and a law whose helper returns `false`
was a counterexample though the law is true. The value of a law now
goes through the return frames as a step of a process does (`Settle`).
More calls inside each other than `max_stack` stop the check and say
so. test/step103_law_helpers_test.exs: eleven checks, ten of them
failed before.

The lines of a node that stops and of one that starts list the node's
processes, and `:global.registered_names/0` lists the names, in the
order of the terms now. Before, it was the order in which TLC's CHOOSE
takes the elements of a set, which is fixed for a set but not said
anywhere; for the pids of a node it was the same order (a node with
three processes prints as before). No count of states moved.

## Steps of one node taken together (step 105)

A scenario option, `node_steps: :together` (with `nodes:`), that makes
fewer states of what one node does by itself. The default is
`:apart`: nothing changes for a scenario that does not ask.

What makes a step. A process runs until it does something another
process could tell: a send, a receive, a call of the kernel (a new
reference, a timer, a name, a monitor, ...), a return of a callback,
and with `shared_ets` every use of a table others can see. Each of
those ends a step, and TLC takes the steps of all processes in every
order. On two or three nodes much of that is nobody's business but the
node's: its tables, names and persistent terms cannot be read from
another node.

Two things are done with `:together`:

  * What a process does between two uses of a shared table is one step
    where no other process of its node can run before it has gone on:
    every other process of the node is dead, has returned, sleeps
    (a receive that takes no message, for a time that has not come,
    which under `clock: :quiet` comes only when nobody can take a
    step) or waits for a start on the node. A process in any other
    receive, and an idle server, can be sent a message from another
    node at any moment; with one of those on the node nothing is
    joined.
  * A step that only the process or its node can tell is taken before
    all other steps, not in every order with them: a new reference, a
    unique integer, a persistent term read or written, a look for a
    name of the node, `Process.flag`, a new timer, the start and the
    end of a sleep, a callback of a GenServer that returns `:noreply`.
    Not among them, because another node can tell: `register` and
    `unregister`, `Node.list/0`, monitors, `cancel_timer`, `spawn` and
    starts, every send, and the step that takes a message.

Why the same runs are there (the argument is in GlaKernel.tla, at
`GlaAlone` and at `GlaFirst`). Every step that the model with the
steps apart could take in between is a step of another node or of the
kernel. It reads and writes nothing the joined or early step reads or
writes, and cannot end the process or wake a process of its node, so
the two can be swapped: a run with the steps apart has the same steps
of every process in the same order, and the same end, as a run that is
still there. Three things carry that and are checked in every state
(the invariant `GlaNodeStepsOk`): no `:global` name or lock, no link
between processes of two nodes, no exit signal from one node to
another. A run that has one stops the check, and the check is done
again with the steps apart (the result has the states of the first
attempt in `stats.node_steps_first`). A row of early steps that came
back to a state would keep every other process from running: after 16
that could go round, one state is taken with all its steps.

What is not promised. The states in between are not visited, so a
property of every state could tell: with `invariants:`, `props:`,
`refines:`, `properties:` or a check by name that is not about the end
of a run the steps stay apart, and so they do with `async_signals`,
`lifecycle`, `replay:`, `registry: :source`, one node, or a clock that
is not quiet. What is read from the end of a run (`finally:`,
`observe:`, the outcomes, a deadlock, a crash) is found as before. A
stop of a node is the one step that is not swapped but compared: it
leaves the same state before the early step and after it, except for
how many references the process had made, which names the references
a process of that node makes after the node has started again. The
argument is one on paper; it has not been proved with a tool, and
what stands for it is below.

Checked (test/step105_node_steps_test.exs, three nodes, a process on
each, apart and together; the same verdict and the same ends of runs
in both):

  * tables of three nodes and a token passed round: 1 185 distinct
    states apart, 78 together;
  * what a table says depends on which of two messages from two nodes
    is taken last: both orders are found (1 395 and 136);
  * a reader that a message from another node wakes between two writes
    of a process of its own node: the four things it can read are all
    found, and the law "the rows are equal" fails in both (700 and
    644: almost nothing is joined, the reader could run);
  * the same with a reader that sleeps: one outcome (234 and 178);
  * a writer linked to a process of another node, which ends it
    between two writes: stopped after 8 states at the link, done again
    apart, three outcomes.

That the conditions matter: with "the others cannot run" taken out of
a copy of the kernel, the reader scenario finds two of its four
outcomes and misses the other two. With the invariant taken out, the
linked writer still has its three outcomes (once the exit signal is on
its way the steps are apart anyway), so the link in the invariant is
caution and not something a scenario here needs.

The same scenarios apart and together (`GLA_NODE_STEPS=0` and `=1`
force it for every scenario that qualifies; `GLA_OUTCOMES=FILE` writes
the verdict, the property and a hash of the ends of runs of every
check): steps 83, 87, 89, 91, 92, 96 and 99, the default tests of
steps 94, 97, 98 and 101, step 94's conflict while parted, step 98's
join, line_conflict and apart_conflict, and step 101's held. Of
116 checks 66 qualify, 9 of them with a counterexample (the other 14
counterexamples are of scenarios that stay apart, most for `:global`);
in none does the verdict, the property of the counterexample or the
set of ends of runs differ. Distinct states and seconds of TLC,
on a machine that was doing much else (the seconds say little):

                                        apart    together          s      s
    steps 83, 87, 89, 91, 92, 96, 99
      38 checks that qualify          199 785     197 581        461    412
      of them three_nodes_pg          146 464     145 282        262    237
              two_nodes_beam_monitor      198         162
              node_restart_twice          242         221
    steps 94, 97, 98, 101, default
      24 checks                       236 237     208 326        759    724
      of them group_three_found        11 411       9 564         36     34
              group_three_line_join    30 789      27 393         72     50
              group_three_withdrawn    35 542      34 120         51     64
              group_two_join            4 391       3 840         14     13
              group_node_restart_held  17 922      15 536         40     28
    step 94, conflict while parted     95 880      92 445        158    149
    step 98, join                      51 815      26 826         59     36
             line_conflict            102 419      94 696        258    113
             apart_conflict           607 336     558 010        823    801

The gain is where a node has work of its own between messages: little
in Group, whose shards mostly send, receive and read `Node.list/0`,
and whose tables are private (`shared_ets` is off, so there is nothing
to join; only the early steps count).

Two searches that did not end before were tried with it, 30 minutes of
TLC each, four workers, on the loaded machine: three shards that start
at the same moment with all links (1 011 026 distinct states and
209 712 still to visit when it was stopped), and step 98's
connected_conflict (1 002 208 and 148 490). Neither ended. Both are a
product of what three shards do with their messages, which this does
not touch.

So the default stays `:apart`. Nothing was found against the option,
but it buys a tenth of the states where it was wanted, and a pass
would rest on an argument that only tests stand for.

## After a review: a node that stops, the options of unique_integer, what a result says it covers

Three things a reviewer found, each run before it was changed.

`node_steps: :together` with a node that stops lost an end of a run. A
server of b sends `:armed` to a client of a, sets `trap_exit` and
returns `{:noreply, :after}`; the client, told, stops b; the law reads
the server's last state. Apart: `:before` and `:after`, 31 states, a
counterexample of `:one_outcome`. Together: `:after` only, 23 states,
an exhaustive pass. The return was a step taken before all others, so
the stop could not come before it; and the notes of step 105 said a
stop "is compared, not commuted", which is wrong for a server's
committed state. Now `GlaNodeStepsOk` has no node that stops or has
stopped, and such a scenario is checked again with the steps apart
(both give the two ends; `test/step105_node_steps_test.exs`). The
on/off comparison of step 105 had restart scenarios in it and did not
find this: none of them had a law that reads a server of the node
that stops.

`:erlang.unique_integer/1` did not look at its options. On the BEAM
`unique_integer([:bogus])` is an ArgumentError and
`unique_integer([:monotonic]) > 0` is false; the model gave `true` for
both. Now the options are a list of `:positive` and `:monotonic` or
badarg, and without `:positive` the integers begin above the scenario's
least integer (negative, in the order of the calls). Nine statements
against the BEAM in `test/step103_node_identity_test.exs`. Still not in
the model: which numbers, and that the integers without `:monotonic`
are in no order.

Every result said "one node; distribution is not covered" and
"properties may observe committed server state, client results and
completion only". The first line is now made from the scenario (the
nodes, the links at the start, `auto_connect`, what moves a link), and
the second says what the view has.
## Step 106: random search

`search: {:random, runs: N, depth: D, seed: S}` (and `mix gla.check
--random N [--depth D] [--seed S]`) runs TLC's simulation mode: N runs
of at most D steps, each taking one enabled step at random. For a
scenario whose states do not end in the time there is.

What it reports. A violation is a counterexample like any other (the
trace is a run of the model; the result says it was found by a random
search, and with which seed). No violation is a kind of its own,
`:no_violation_found`: never a pass, `exhaustive: false`, exit status 2
from `mix gla.check`, and `GlaPlus.Laws.check!/2` does not take it, with
`exhaustive: false` either. When no run reaches the end of the scenario
within the depth the result is inconclusive (vacuous). Overflow and
unsupported code are reported as in the full search.

Refused, with an ArgumentError: `checks: [:one_outcome]` (a claim about
every run), `properties:` and `refines:` (what simulation does with a
temporal formula on a run cut at its depth is not established).
`observe:` is taken, and no ends of runs are collected. `node_steps` is
always apart.

What was learned of TLC's simulation mode (2.19), by running it:
`num=N` is the number of runs in all; a run cut at the depth is silent;
invariants are checked on every successor of a state that is visited;
a clean end prints no "Model checking completed"; a finished run keeps
taking the stutter step to the depth; with one worker a seed gives the
same runs again, with more it does not.

Simulation never normalizes a state, and a function made with EXCEPT
stays a closure over the state before it: on Group with three nodes it
made 42 states in 22 minutes. An invariant that is always true and
compares the state with itself (`GlaSimNormalize`) makes TLC write the
functions out: 767 -> 15 676 states a minute at depth 20. (The cause is
inferred from the stacks; the effect is measured.)

Measured on step 98's mutant "a node that goes takes every other
node's members" (`line_link_goes`): the full search finds it in 74 s
(17 848 distinct states, depth 370); 20 runs of depth 500 with seeds 1,
2 and 3 find it in the first run, 37 to 46 s, about 2 200 states. This
mutant breaks the law in nearly every schedule: it says the mode works,
not that it finds rare schedules. A run of 370 steps takes 10 to 15 s
here, so 1 000 runs are hours on one worker.

Step 101's copy that keeps a node's generation after `nodedown` (the
full search: 5 437 distinct states, 20 s): 40 runs of depth 600, seed
1, find it after 1 824 states, 17 s. The code as it is, the same
search: no violation in 40 runs, 44 655 states, 89 s
(`test/step101_group_node_restart_test.exs`, `random:`). Both mutants
tried so far show in the first run or nearly; neither is a rare one.

Not measured: a mutant that few schedules show, and the searches that
do not end (three shards at once, the connected conflict). Not tested:
a trace with a stutter step in it, a time limit in this mode, more than
one worker beyond that the runs differ.

## Step 107: laws for distributed programs

Steps 86 to 102 each wrote their laws by hand: "never two", "the same
on both sides", "one again", each a function of a fixture with the
names of that scenario's processes in it. Step 107 gives the ones that
do not depend on the program as entries of `GlaPlus.Laws`, told what to
look at (the guide, "Laws on several nodes").

What made that possible is one extension: an entry of `finally:`,
`invariants:` or `observe:` can be `{Module, :function, args}`, a
function of the view and of arguments that the scenario writes out as
it writes a process's (`{:pid, name}` included). Before, a property
function took the view and nothing else, so a law could not be told
which processes it is about. A closure in a scenario is still not
possible (a scenario is data that becomes TLA+ text); a function that a
law is to call is named, `{Module, :function}`, and the law calls it
with a computed call, which the compiler turns into a choice among the
exported functions of that name and arity in the scenario's modules.
The view has two keys more: `down` (the nodes that are stopped) and
`pids` (the pid of every process of the scenario, by name).

The laws (`GlaPlus.Laws.Distributed` has the functions; a
counterexample names them, with what they were given in its reason):

  * `converges(observe, instances)`, `finally:`. Every instance of a
    node that is up is observed with the same value. Precondition
    (`when: :linked`, the default): every two of the instances' nodes
    that are up have a link in the last state; otherwise the law says
    nothing, and `ends_linked(nodes)` beside it reports the run that
    ended apart. It cannot see anything before the last state: whether
    the repair exchange ran, whether an anti-entropy timer had its turn.
    That is the scenario's to drive, and a run where it did not happen
    is a counterexample, not an excuse. It compares what the observer
    returns and nothing else.
  * `at_most_one(pred, instances)` and `exactly_one`, `invariants:` or
    `finally:`. The predicate is true of at most one (of one) instance
    of a node that is up. `when: :linked` leaves out the states where
    the instances' nodes do not all have their links; `when: :always`
    takes all. It cannot tell "linked" from "has repaired": the link is
    back before the program has acted on it, so the invariant fails
    there for a program with two while apart (step 89 found that for
    `view.connected`; it is the same here).
  * `live_owner_kept(claims, holder, instances)`, `finally:`. For every
    key that a process alive at the end was seen to hold, every
    instance names such a process as its holder. This is not the law as
    one would say it ("who held it and lives still holds it"): the view
    has no history, so "held" is what `claims` reads from what a client
    returned or a server recorded, and of two live claimants of one key
    the law takes either (a conflict that was decided leaves a live
    loser). A holding nobody recorded is not protected; a claimant that
    ended, or a client that is not in `keep_alive`, is no claimant; a
    claim given up on purpose has to be left out by `claims`. The law
    returns true or false; who has the key instead is in the trace, or
    in `terminals` with `observe: Laws.owners(...)`.
  * `checks: [:no_stale_incarnation]`. At the end, neither the state of
    a living server nor a row of an ETS table that a living process
    owns holds the pid of a process that ended when its node was
    stopped. Its sibling `:no_dead_pids_in_tables` is the same search of
    the rows for any dead pid. `:no_dead_pids_in_state` was read first:
    it searches the state only (tuples, lists, improper lists, maps
    with their keys, closures' environments), never the tables, and it
    is unchanged. None of the three looks at references, mailboxes,
    process dictionaries, persistent terms, the variables of a process
    that is no server, or the tables the model keeps itself for
    `Registry`, `:pg` and `:global`. These two are kernel state (the
    heap of tables, the reason a process ended with), so they are
    checks by name and not functions of the view.
  * `partition_heals(scenario, {from, to})`. The scenario with a client
    more on `from` that calls `Node.disconnect/1` and `Node.connect/1`
    for `to`. Nothing is invented: it is what steps 89, 94 and 98 put
    into their clients, as a process of its own, so the cut comes at
    every moment. With `auto_connect: true` a send makes the link again
    by itself. It costs states: two leaders that watch their nodes,
    4 368 distinct states; three with one link cut, 9 184; three with one
    node cut off from both others, 245 957 (not in the default tests).

test/step107_distributed_laws_test.exs has each on a small program
that keeps it and on one that breaks it (test/fixtures/dist_laws.ex),
27 tests; every law has a counterexample with its name:

                                              verdict        distinct
    a law with arguments (finally, observe)   pass                168
      ... false                               answered/3          168
    converges: additions sent to the peer     pass                168
      what arrives replaces what is there     converges/4         198
      the states, the peer's pid in them      converges/4         168
      ends apart, when: :linked               pass                 69
      ends apart, when: :always               converges/4          59
      ends apart, with ends_linked            ends_linked/2        59
    at_most_one: the least name leads         pass                 16
      both lead                               at_most_one/4         9
      ... in finally, exactly_one             exactly_one/4         9
      apart for good, when: :always           at_most_one/4       224
      apart for good, when: :linked           pass                432
    a pid of a stopped node, monitored        pass                 23
      kept in the state                       no_stale_incarnation 15
      kept in a row of a table                no_stale_incarnation 15
      ... :no_dead_pids_in_state              pass                 15
      ... :no_dead_pids_in_tables             no_dead_pids_in_tables 15
      a process that ended by itself, a row:
        :no_stale_incarnation                 pass                 30
        :no_dead_pids_in_tables               no_dead_pids_in_tables 30
    live_owner_kept: only the owner gives back  pass              168
      anybody gives back                      live_owner_kept/5   198
      ... observed with owners/3              pass, several ends  200
      ... the owner not kept alive            pass                200
    partition_heals, the set: no repair       converges/4       1 617
      the whole set sent on nodeup            pass             14 049
    partition_heals, two leaders: :always     at_most_one/4       558
      invariant, when: :linked                at_most_one/4     1 052
      finally: exactly_one, ends_linked       pass              4 368
    three leaders, a - b cut: finally         pass              9 184
      invariant, when: :always                at_most_one/4       788

(For a counterexample the number is the states found when the search
stopped.) Two of the passes are passes because the law says nothing:
the run that ends apart under `:linked`, and the owner that is not kept
alive. They are in the tests as what the law does not cover.

The same laws on code that was not written for them, with the verdict
and the states (generated, distinct) before and after:

                                              before              after
    step 89, `exclusive/1` and `exclusive_while_connected/1`
      -> at_most_one, :always and :linked
      lock_law_connected       pass          1 225     620     1 225     620
      lock_law_used            pass          6 357   2 616     6 357   2 616
      lock_law_forgetful       no_leftover_locks
                                             1 124     581     1 124     581
      lock_law_apart           counterex.      403     216       403     216
      lock_law_apart_connected counterex.      552     283       552     283
    step 94, `both_read_the_same/1` -> converges (pair/5)
      group_two_join           pass         17 793   4 391    17 793   4 391
      group_two_join_original  pass         17 793   4 391    17 793   4 391
      group_two_leave          pass         19 854   5 222    19 854   5 222
      group_two_death          pass         21 453   5 624    21 453   5 624
      ..._mutant_join_agree    pass         17 793   4 391    17 793   4 391
      ..._mutant_join          join/1       17 790   4 391    17 790   4 391
      ..._mutant_leave_agree   pass         19 854   5 222    19 854   5 222
      ..._mutant_leave         join_and_leave/1
                                            19 851   5 222    19 851   5 222
    step 101, `checks: [:no_stale_incarnation]` added
      group_node_restart_stops pass          2 698   1 064     2 698   1 064
      ..._again                pass         74 621  16 914    74 621  16 914
      ..._again_own            pass         74 630  16 920    74 630  16 920
      ..._registers_on_a       pass         72 385  15 866    72 385  15 866
      ..._held                 pass         80 899  17 922    80 899  17 922
    step 98, group_three_withdrawn (its own law, unchanged)
                               pass        188 597  35 542   188 597  35 542

"Before" is commit c0a595f in a copy of its own, "after" this step;
`GLA_STATES` wrote the numbers. (Step 94's two mutants agree and read
the wrong thing: the agreement holds for them as it did, and the law
of the scenario finds them.) The two
counterexamples of step 89 are now `at_most_one/4` instead of the
fixture's functions, found after the same states.

New with the laws, on Group:

  * step 101's copy that keeps the rows of a node that is gone was
    found by the scenario's own law (2 690 generated, 1 061 distinct).
    With no law at all and `checks: [:no_stale_incarnation]` it is
    found after the same states: the rows are rows of the shard's ETS
    tables with the pids of b's processes in them. With
    `:no_dead_pids_in_state` it passes (2 692, 1 061): that check does
    not look at tables.
  * step 98's `withdrawn` passes with a law that says what the code
    does. With `live_owner_kept` (a registered "k", was answered :ok and
    lives; the holder is what a's and b's clients read last) the same
    run is a counterexample, 188 594 generated and 35 542 distinct: the
    law that is not written for the scenario reports the registration
    that is lost (step 98's reproduction on two real nodes is of this).


What was not done. No law says "eventually" or "after the repair": a
temporal form was not tried (the model is run from `INIT` and `NEXT`
with no fairness condition). `live_owner_kept` has no pass on Group's
code, only on the fixture: Group's scenarios with a conflict that is
decided are minutes of TLC. Step 94's scenarios that give their own
`finally:` (the conflicts, all `:slow`) and step 98's on three nodes
keep their hand-written laws. A scenario with one of the two new checks
does not take the steps of a node together (`node_steps: :together`):
they are about the end of a run and could be among the checks that
allow it, which was not looked into. Of the tests tagged `:slow`, one
was run after the change (step 94's join while the shards find each
other, whose counterexample is now `converges/4`).

## Step 108: crash points

Step 104 found a blind spot: a process is killed between two of its
steps, and a callback that writes two rows of its own table is one
step. A write of a table by its owner ends no step (nobody else sees
the table) and neither does a call of a function, so "killed between
the two writes" and "killed between two requests that a stub does in
the calling process" were not among the runs. Issue 32 of Group was
found only after a fixture put a step there by hand.

Three scenario options, all off by default
(test/step108_crash_points_test.exs, test/fixtures/crash_points.ex):

  * `ets_steps: :owner`. A write of a table by its owner ends a step
    when the table has an heir (insert, delete, update, `new` with an
    heir, `setopts`, `give_away`). Why only with an heir: a table
    without one is gone with its owner, so a kill between two writes
    of it leaves exactly what a kill at the end of the step before
    leaves, and that is already a run. The heir is who can tell.
    (Tables that other processes read are `shared_ets`, where every
    use is a step already.) Reads are no steps.
  * `yield_after: [{Mod, :fun, arity}]`. The return of each of these
    functions ends a step. This is for a server whose requests a stub
    does in the calling process, as Group's Data since step 90: the
    place where the caller can be killed is between two requests, not
    between two writes of one request, which the server would finish.
    The function is named as the code calls it; with a stub in its
    place the stub's return is the step. A function that the code of
    the scenario never calls is an error (a misspelt name would be a
    check without the steps asked for).
  * `extra_steps_in: [names]`. The processes that get these steps; the
    default is all. The steps cost states, and only a process that can
    be killed needs them.

How it is done. The translator already cuts code after every use of a
table when `shared_ets` is on (`OYield`), and the kernel's `Settle`
takes such an end of a step back when the step used no table that
another process can see (`h.uses = 0`). `ets_steps: :owner` has the
code cut at the same places and makes a write of a table with an heir
count as a use (`TabUsed` in GlaLib.inc); `yield_after:` adds an
`OYield` after the call with the heap marked as used
(`GlaStepMark`). GlaKernel.tla is not changed; GlaLib.inc has the two
operators and the generated module two constants (`GlaOwnerEtsSteps`,
`GlaStepProcs`). A function of `yield_after:` counts as one with an
effect, so a closure that calls it is process code, as with any
effect; reached where code was written without steps it stops the
check as unsupported, it is not skipped.

Where the translator cuts. Two writes written one after the other, two
writes of one closure (`Enum.each/2`, `Map.new/2`, `Enum.sort_by/2`,
`:lists.foldl/3`, a fun called directly, `Map.get_lazy/3` were tried)
and two writes in the protected part of a `try` are all steps of
their own. Code that is written as one operator is not cut; a step
that wrote twice says so (`GLA_ETS_BATCH`) and the result is "not
exhaustive", as with `shared_ets`.

With `node_steps: :together` the new ends of steps are joined like
those of a shared table: where no other process of the node can take a
step before the writer has gone on (`GlaAlone`). A process that could
send the exit signal is not asleep, so nothing is joined over a crash
point that matters; an exit signal from another node is unsupported in
the kernel as before, and a stop of the node takes the tables with it.
The tests run the same scenario apart and together and compare the
ends of runs.

The scenario of the tests: a server whose table has an heir writes two
rows in one callback (or does two requests to a store, each a row and
its index); another process asks for the write and kills the server at
any moment after; the heir reads what is left. Distinct states:

    two rows, as it was                      46   both or none
    two rows, ets_steps: :owner              90   and one row without the other
    two requests, as it was                  46   both or none
    two requests, yield_after: the store     82   and the first without the second;
                                                  never a row without its index
    two requests, ets_steps: :owner         130   and a row without its index
    on two nodes, ets_steps, apart          296
                             together       296   the same ends of runs
    on two nodes, yield_after, apart        164
                               together     164   the same ends of runs

(Together nothing is joined here: the heir waits in a receive, so the
writer is never alone on its node. With a killer that sleeps first,
both give the one end "both requests", 108 states each.)

`extra_steps_in: [:writer]` gives the same as all processes, and
`[:heir]` the same as no option. On the BEAM: the server stopped
between its two writes and killed there leaves the first row (and
its index) to the heir, which is the end the options add.

Issue 32 again, with step 104's scenario and no step written in the
fixture (the requests to Data are step 97's again, done by the shard
in one step):

  * `yield_after: [{GenServer, :call, 3}], extra_steps_in: [:lshard]`:
    the law is false, and TLC's run is the issue's: the left shard
    takes the `replica_cluster_open`, has Data's answer to
    `put_remote_cluster_epochs` (data.ex:388) and is dead.
    393 100 distinct states (1 975 142 generated), depth 285, 637 s
    (the fixture's step: 393 019 and 723 s).
  * `ets_steps: :owner, extra_steps_in: [:lshard]` (the left shard's
    tables have an heir, the right shard's have none): the law is
    false, with the shard killed among the writes of
    `put_remote_cluster_epochs`. 772 039 distinct states (3 622 427
    generated), depth 343, 1 374 s, with 32 return frames: at the
    default bound of 16 the search stopped as inconclusive ("stack
    bound exceeded") after 761 711 states and 1 790 s. Code that is
    cut at every use of a table is called through return frames, so
    the option needs a deeper stack than the same code without it.
  * The control, no option: step 104's "the two requests in one step"
    passes as before (159 384 distinct states).

Defaults. The options change nothing when they are not given: the
state counts of 65 checks (steps 23, 56, 83 and 99, `GLA_STATES`:
name, verdict, generated, distinct) are the same line for line before
and after.

Not covered: a kill between two writes of a table without an heir is
not a run of its own (argued above, not checked against a model that
has it); writes in code written as one operator; a process killed
inside a kernel call. `yield_after:` takes functions of the scenario's
modules and stubs; one that the translator handles itself (a call of
the kernel, an ETS function) is refused as "not called".

## Step 109: Group's Data as a process

Since step 90 a shard of a scenario did the requests to
`Group.Replica.Data` itself and owned the tables. Two things followed,
both met in step 104: no kill between two requests (step 108 gives
that as an option), and one shard a node, because two shards would
share Data's tables. Here Data is what it is on a node: a GenServer
of its own, registered as `:g_data`, that owns every table; the
shards read the tables and call it (`shared_ets: true`;
test/step109_group_data_process_test.exs,
test/fixtures/group_data_proc.ex). The stub of `GenServer.call/3` is
gone and nothing was added: Fix.GroupDataServer is `Data.init/1` and
`Data.handle_call/3` behind the registration of the name, and
Fix.GroupProcShard is `Group.Replica.init/1` behind the registration
of the shard's name.

What it cost to translate: nothing. No construct was unsupported, in
Data as a server or in the shards with tables they do not own, and no
step wrote a table twice (the passes without a timer are exhaustive
by the checker's account, where step 97's passes with tables that
changed hands were not). The generated module is 10 MB as before, the
translation 6 to 18 s.

What it costs to search. Every use of a table is a step, a request to
Data is a call and an answer, and the steps of the two nodes are taken
in every order. Distinct states and TLC's time, four workers, beside
other searches:

                                             stubbed     Data a process
    step 94's join, nodes started together     4 391           68 984    78 s
      the right node started after the left                     1 990    15 s
    issue 32, no kill, together               11 075          159 730   336 s
      one after the other                                       7 245    27 s
    issue 32, killed at any moment           393 019          196 362   489 s
      (stubbed: with the fixture's step and the nodes together;
       here: one after the other)

Almost all of the cost is the start: two nodes that make 18 tables
each and whose shards find each other, every step of one in every
order with the steps of the other. With the right node started
100 ms after the left one (the quiet clock: the left node has done
all it can before the right one starts) the join has 1 990 states
where step 94's stubbed scenario has 4 391. `node_steps: :together`
joins nothing here (68 984 states for the join with it as without):
an idle server is not asleep, and Data is idle whenever a shard
works.

Issue 32, with no step written for it and no option. Two nodes, one
shard each, the right node started after the left. Both connect
"blue"; a process of the left node kills the left shard at any moment
after the right node's connect has answered; the left client starts a
shard as the supervisor does (the tables are Data's and stay), joins
"room" in "blue" and reads both nodes. The law "both have the member
and both route "blue" to both nodes" is false: 196 362 distinct states
(842 429 generated), depth 774, 489 s. TLC's run: the left shard takes
the `replica_cluster_open` and calls Data with
`put_remote_cluster_epochs`; while Data does the request the shard is
killed; Data finishes and its answer goes to nobody; `add_cluster_node`
is never asked. The new shard's probe is answered with a hello of the
revision Data already has. At the end the left node has the member
and routes "blue" to itself, the right one routes to both and has no
member. This is the issue's sequence at the place the issue names,
across a real request boundary. Without the kill the law holds with
one outcome, exhaustively (7 245 states; 159 730 with the nodes
started together).

Issue 33, two shards a node. Two nodes, each with Data and two shards
(six servers and two clients), started one after the other. Only the
left shard 0 has an anti-entropy timer within the scenario (1000 ms,
two turns); `Group.get_config/1` is replaced for that, and the clock
of the leases is what a shard was told, as in step 104. The sequence
is the one of step 104's real nodes: the right client's member joins;
the left shard 0 is told a time beyond the lease and takes no message
from 500 to 1200 (a sleep in a callback for `:sys.suspend/1`); its
timer fires at 1000; at 1100 the left client calls what
`Group.connect/2` calls. No row is written by a fixture: the row of
lane 1 is the one the left shard 1 wrote when it found the right
shard 1.

                                              distinct   generated
    one shard a node: the member is back         8 890      26 221    25 s
    two shards, the shards 1 held from 400/500:
      the lease ends, nobody connects: back     20 946      72 981    38 s
      the issue's sequence: stays away          66 148     299 805   128 s
    two shards, all four free: stays away    1 413 085   7 838 134  3 044 s

With the shards 1 held (each takes no message from the moment both
have found each other until after the reads, as shard 0 does for a
while) the law "the member is on the left node at the end" is false
and the run is the issue's: the timer's turn ends the lease of lane 0,
and the node is not retired, because Data has the row of lane 1; the
probe of epoch 1 carries revision 1; the right shard 0 answers "not
ready"; the `cluster_connect` behind the turn sends the
`replica_cluster_open`; the right shard 0 takes it (and tells its
shard 1, which is held); the next turn repeats the probe with the same
epoch, the answer is "ready", no heads are sent; the discovery is over
(epoch 1, nothing pending) and the left shard 0 has no member. The
control beside it, the same with nobody connecting, has the member
back, so the held shards are not what keeps it away; and with one
shard a node the same sequence has it back, as on real nodes. With all four shards free the law is false too, and the run is the
same one with the right shard 1 taking what its shard 0 tells it of
the `replica_cluster_open`: 1 413 085 distinct states, depth 904,
51 minutes for the law and 33 more for the ends of all runs (the test
is tagged slow, with a limit of 90 minutes for TLC). The two with the
shards 1 held are the quick form of it. With only the left shard 1
held the search did not end in 45 minutes (885 807 states, depth 732
of about 900) and is not kept as a test.

What is and is not covered. In the model now: Data's own process and
mailbox, a shard killed while Data works for it, the tables outliving
a shard, clients that read Data's tables and call Data as
`Group.connect/2` and `Group.join/4` do, two shards of a node with
Data's tables between them, and their cross-shard messages. Not: a
kill of Data (the supervisor would stop the shards with it), Group's
supervisors themselves (the client starts the shard again), nodes
started at the same moment in the scenarios with a kill or two shards
(only in the two without), more than one kill, the anti-entropy turns
after a restart, and everything the stub sets of steps 94 to 104
replace (their lists stand). The small stubbed scenarios of steps 94
to 104 are unchanged and stay the fast controls.

## Step 110: fewer states between nodes

(Of the two things built here, the first -- `GlaTimesOut`, a receive
with `after 0` that gives up before all others -- lost an end of a run
and was taken out in step 115. What is said of it below is the record
of what was built, not of what is there.)

Step 105's option took a tenth off the searches it was made for, and
the two that did not end still did not. A reviewer named three causes
it might have: `GlaAsleep` is too narrow (a client that waits for the
shard of its own node counts as able to run); a receive with `after 0`
costs steps of its own, and the calls that only the node can tell are
more than `GlaLocalOps` has; the messages on their way are delivered
in every order. None of the three had been measured. So the searches
were profiled first. What was built is one half of the second, and one
thing that was not among them.

### The profile

A copy of the model with an action constraint that prints a line for
every transition (the action, what the step ended with, whether
`GlaAlone` held for the process, and if not which process of its node
could run), and an invariant that prints, for every distinct state,
how many messages are on their way and to how many receivers. Steps
together as of step 105. The three searches that take long were
stopped after ten minutes ("+").

                              join  line_conflict  apart_conflict  at_once  connected_conflict
    transitions            94 288        432 198       735 853+  692 094+     881 634+
    distinct states        26 826         94 696       174 932+  226 572+     193 600+
    share of the transitions, %
    a message is delivered   23.9           29.5           39.1      44.5         19.9
    an exit signal is
      delivered                 -           24.2           14.0         -            -
    a receive with `after 0`
      gives up                8.5            9.6            8.7         -          2.4
    a client begins a sleep  15.2            7.0            8.4         -          0.8
    a client begins a wait
      without a time            -            0.1              -         -         14.8
    GlaAlone held for        38.8           56.5           60.8      82.7      under 4
    states with messages on
      their way to two or
      more receivers, %       4.8            9.0           13.4      24.2          5.1

("-": none, or under half a percent.)

What keeps `GlaAlone` from holding, where it does not: in join a
process of the node that has just come out of a sleep or a receive
(19 % of the transitions), one that is running (24 %), the shard, idle
with nothing to take (9 %). In the two conflicts a client that is
running (27 % and 29 %; in line_conflict more often than not with an
exit signal on its way to it). In connected_conflict the three
clients, all in `Group.Replica.local_request/3` at once, and their
shards: a running process of the node 56 %, in 20 % with an alias; the
idle shard 15 %. In at_once nearly everything is alone already; a fifth
of its transitions are `Node.list/0`, `monitor_nodes` and
`Process.register/2`, which are not among the calls that go first.

Two lines of the table had no hypothesis. A client that begins a sleep
is never alone (0 % of those transitions): its shard is on the node,
idle, and an idle server can be sent a message by another node at any
moment, so it is no `GlaAsleep`. And the exit signal that Group sends a
client whose registration lost is a quarter of line_conflict: it is on
its way to a client that sleeps and traps exits, and is delivered in
every order with everything else.

### The hypotheses, as switches

Each was tried as a switch on a copy of the kernel before anything was
argued. Most are not sound as written: they are ceilings, to see what
there would be to gain. Distinct states of join and line_conflict
(26 826 and 94 696 with the steps together as of step 105):

    1  a receive with `after 0` gives up first, alone        25 482    74 951
    2  more calls go first: nodes, node_monitor, register,
       alias, unalias, monitor, demonitor (not sound)        26 962    98 515
    3  a receive without a time and with an empty mailbox
       counts as asleep, aliases ignored (not sound)         26 832    94 739
    4  no message is delivered to a process that is
       running (not sound)                                   26 074    89 321
    5  an idle server with an empty mailbox counts as
       asleep (not sound)                                     8 685    49 256
    6  the start of a sleep goes first whatever the others
       of its node do (not sound)                             8 556    49 547
    7  an exit signal to a process that sleeps and traps
       exits is delivered first (not sound)                  26 826    89 592
       1 and 6                                                7 365    36 113
       1, 6 and 7                                             7 365    23 263

  * `GlaAsleep` too narrow (3). True of connected_conflict as a
    description, and not something the kernel can act on: Group's wait
    is a monitor, an alias and a receive whose predicate is compiled
    code; the alias has been sent to the shard; whether a message of
    another node could be taken is not in the state. The switch that
    assumes it gained nothing on the two searches that end. Dropped. It
    was not tried on connected_conflict itself.
  * `after 0` (1). A tenth of the transitions where clients poll.
    Built: `GlaTimesOut`.
  * More local calls (2). Nothing on the two searches (the counts went
    up a little). Not built: a name given on a node is told by a
    message that another node sends to that name, and `Node.list/0` and
    `monitor_nodes` by any link that changes. For at_once, where they
    are a fifth of the transitions, see "The two searches".
  * The order of deliveries. Not sound as proposed: a tells b and c, b
    tells c, and c must see b's message before, between and after a's
    two, and never a's two the other way round; two senders to one
    mailbox are two orders; a message on its way when the link goes
    arrives or is lost. All three are controls now. And there is little
    of it: with clients, 5 to 13 % of the states have messages for two
    receivers at all. The one part that could be argued, no delivery to
    a process in the middle of its code (4), gained 3 and 6 %. Dropped.

What was not a hypothesis: the sleep beside the idle shard (5 and 6,
the same thing from two sides) is two thirds of join and half of
line_conflict. Built, in the form of 6, with what makes it sound:
`GlaDozes`. The exit signal (7) is 5 % by itself and a third of what is
left once the sleeps are out of the way. Not built: delivered first it
would put the EXIT in front of a message that in another run arrives
before it, so it needs a second thing looked for (a message behind an
EXIT in the mailbox of a sleeper), and what it buys is on searches
that end anyway.

### What was built

Both are behind `node_steps: :together`. The default is `:apart`, and
with it the model has the states it had ("Off and on").

`GlaTimesOut(p)`: a receive with `after 0` that has no message to take
gives up before all other steps, where `GlaAlone(p)`. This is no
commutation: a message that arrives before the receive gives up is
taken instead. The argument (at `GlaFirst` in the kernel) is that the
state "waits with `after 0`, nothing to take" is entered by one step G
of p only, G commutes with every step of another node, and so a run in
which the message arrives between G and the timeout is the run in
which it arrives before G, where G ends in a receive that takes it.
Not taken first: a receive with any other time, one that has a message
to take, a process that is not alone on its node.

`GlaDozes`: the step of a process that ends in a sleep (a receive that
takes no message, for a time that has not come) goes first also where
another process of the node can run. The step writes the frame of the
process and nothing else, and nothing reads another process's frame
but the clock. What the kernel cannot see is what the code before the
sleep read: who is alive, the names, the links, which tables there
are. That is not assumed. The process is noted (a new variable,
`gla_doze`: the frame it had and what the step came to) until the
clock moves, and an invariant, `GlaDozeOk`, works the step out again
from the noted frame in every state: where it comes to anything else,
or the process has ended, the check is done again with the steps
apart, as for `GlaNodeStepsOk` (`stats.node_steps_first.why` says
which of the two it was). While a process is noted, a step that would
change which tables there are does not go first, so that no step that
goes first changes what another process's code reads. It needs the
quiet clock, tables that are not shared, and a step that leaves the
dictionary and the tables of the process as they were. The noting
costs no states here: the built kernel and switches 1 and 6 without it
visit the same 7 365 and 36 113.

### Controls

`test/step110_node_steps_test.exs`, each scenario with the steps apart
and together: the same verdict and the same ends of runs, and the ends
are written in the test.

    race         two senders on two nodes, one mailbox, a look without
                 waiting in between: four ends
    cut          a message on its way when the link goes: got, lost
    stop         a message on its way when the receiver's node stops:
                 four ends (checked again apart: a node stops)
    timeout      an answer that races two receives with `after 0`
    triangle     a tells b and c, b tells c: three orders, not six
    down,        a client's wait for a server of its node that the
    call_down    server's end ends (a monitor and a receive; a call)
    beside       a receive with `after 0` beside a process of its node
                 that links itself to it and then sends: four ends
    late         a message sent at the moment a receive's time comes
    doze_server  a sleep beside an idle server that another node tells
                 something when the sleep ends: both answers
    doze         a sleep whose step read the links of the process,
                 beside a process that links itself to it: both ends,
                 found by `GlaDozeOk` failing and the check done apart

That the conditions matter: five copies of the kernel, each with one
condition taken out, and the eleven scenarios run on each (by script,
not in the suite). Each copy loses an end in one scenario, and in the
other ten finds what the model with the steps apart finds:

    GlaTimesOut without GlaAlone            beside: {false, :beside} is not found
    GlaTimesOut for any time that has come  late: {:got, :a} is not found
    GlaDozeOk always true                   doze: true is not found
    gla_doze forgotten after one step       doze: true is not found
    GlaDozeOk looks only at "is alive"      doze: true is not found

The last four turn a counterexample of `:one_outcome` into an
exhaustive pass. Conditions that no scenario here needs, which are
caution: that the sleep's time has not come, that the step left the
dictionary and the tables alone, that a noted process is alive, the
table names in `GlaKindOf`, and `RecvIdx(p) = 0` in `GlaTimesOut`
(without it the step taken first is the one that takes the message).

Two things about writing the controls. `Process.whereis/1` is a step of
its own wherever the compiler can cut, also in a function that is
passed to `Enum.any?/2` and in a recursive one, so a control that read
a name "in the step that ends in the sleep" read it a step earlier;
`Process.info(self(), :links)` is read in the step. And the first doze
control passed on every copy of the kernel for that reason: it was the
copies that showed it tested nothing.

### Off and on

The tests of steps 83, 87, 89, 91, 92, 94, 96, 97, 98, 99, 101 and 107
with the default tags, without those that only start real nodes: 151
checks.

The kernel of before (87962bc) and the new one, both with
`GLA_NODE_STEPS=0`, by `GLA_STATES`: 147 checks have the same states
generated and the same distinct states. The four that do not are
counterexamples of Highlander (step 92) that several workers find at
once, where the count is where TLC happened to stop: two runs of the
old kernel differ in the same four (`highlander_kill_named` 7 867 and
6 666 distinct on the old kernel, 6 719 on the new). With the switch
off `gla_turn` is 0 and `gla_doze` is empty in every state: both are
written only where `GlaFirst` is not empty.

The new kernel with `GLA_NODE_STEPS=0` and `=1`, by `GLA_OUTCOMES`: in
none of the 151 does the verdict, the property of the counterexample,
or the number and the hash of the ends of runs differ. 61 are taken
together, 14 of them with a counterexample; 49 fall back, all for
`GlaNodeStepsOk` (a `:global` name, a node that stops) and none for
`GlaDozeOk`; 41 do not qualify. (Of all 151: 91 passes, 43
counterexamples, 17 unsupported, as the tests expect.)

### What it buys

Distinct states; seconds of TLC with four workers on a machine that
was running a second search and the suite (they say little).

                                apart   step 105   step 110       s      s
    step 98, join              51 815     26 826      7 365     126     26
             line_conflict    102 419     94 696     36 113     257     76
             apart_conflict   607 336    558 010    216 530   1 223    491
    step 101, held             17 922          -          -      39     33
    the 38 passes among the
      61 taken together       362 887               277 832     600    498
      of them three_nodes_pg  146 464    145 282    145 282     147    169
          group_three_withdrawn 35 542    34 120     14 531      57     29
          group_three_line_join 30 789    27 393     11 512      57     25
          group_three_found    11 411      9 564      4 179      27     15
          group_two_join        4 391      3 840      1 880      15     12

(apart_conflict together took 196 s when less else was running.)
Step 101's held does not qualify any more: its check,
`:no_stale_incarnation`, is not one of those that are about the end of
a run only, and its node stops. No pass has more states with the
option on.

So Group's scenarios with clients are at 14 to 51 % of their states,
where step 105 had them at 52 to 96 %. Where no client sleeps or polls
beside a server (`three_nodes_pg`) nothing changes.

### The two searches

Thirty minutes of TLC each, four workers, the option on.

    three shards that start at once, all links
        1 771 018 distinct, 373 675 still to visit   (step 105: 1 011 026, 209 712)
    step 98's connected_conflict
        1 039 938 distinct, 146 300 still to visit   (step 105: 1 002 208, 148 490)

Neither ended, and in neither is the queue falling. That more states
were visited in at_once says the machine was less loaded, not that the
search is nearer its end. Nothing built here touches them: in at_once
no client sleeps or polls, and in connected_conflict what is not alone
is the three clients waiting for their shards, which is the first
hypothesis and could not be built.

For at_once the switch that was not built was tried as a ceiling:
`Node.list/0`, `monitor_nodes`, `Process.register/2` and the calls for
aliases and monitors taken first where a process is alone, sound or
not, on the kernel of step 105. Thirty minutes, four workers:
1 557 351 distinct states and 425 505 still to visit, the queue
rising. So the fifth of at_once's transitions that those calls are is
not what keeps it from ending. 44 % are deliveries, four fifths of
them to a process that is in the middle of its code: three shards
starting, in every order of what they send each other.

### connected_conflict from a settled start

Asked: is it the discovery that makes connected_conflict large? The
shards are started one after the other, a second apart, with every
link there from the start, so each has found the others before the
next starts; the three clients register "k" at the same moment a
second after the last. The law is connected_conflict's. Thirty minutes
each, four workers:

    steps apart      1 123 237 distinct, 155 242 still to visit
    steps together   1 037 190 distinct, 152 339 still to visit

It does not end either way, so no test was added. The size is in the
three claims at one moment and what the three shards do about them,
not in how the shards find each other.

A smaller one was tried as well: the same start, a and b register at
the same moment and c registers nothing, with a law of its own (of
those answered :ok the later keeps the key on all three shards, the
other was sent the signal, c was sent nothing). Apart: 865 222
distinct and 62 752 still to visit after thirty minutes. Together:
751 823 and 64 629. No end, and no test.

### What the argument does not prove

  * That `HeapOf` is all that pure code reads. The generated `Step` is
    an operator of the process, its frame and that record, and a read
    of a variable of the kernel from generated code would not be seen
    by `GlaDozeOk`. There is none in the generated module of step 98's
    join (looked for by name); nothing in the kernel enforces it.
  * `GlaDozeOk` is looked at in the states that are visited. That a
    state in which the noted step comes to something else is among
    them rests on the steps that go first changing nothing that
    `HeapOf` shows another process. That is argued in the kernel, call
    by call, and has no scenario of its own.
  * `GlaTimesOut` rests on `GlaAlone` staying true from the step into
    the receive to the timeout, as step 105's joined steps do, and on
    only p taking from p's mailbox.
  * As in step 105: nothing here is proved, the states in between are
    not visited, and a property of every state keeps the steps apart.
    The comparison is of verdicts and ends of runs of the scenarios the
    repository has, most of them Group's, and of eleven controls.

The default stays `:apart`.

## Step 112: random search on rare violations

Step 106 measured the random search only on violations that show in
the first run. Here it is run on three counterexamples whose full
search is long and whose trace is long, with five seeds each, one
worker, `observe: false`, every run under `perl -e 'alarm 900'` and a
TLC limit of 800 s. The scenarios are the existing tests, unchanged
except for `search:` (scratch copies of the test files, not kept).
Measurement only; nothing in `lib/` or the kernel was changed.

Caveat that applies to every time below: the machine was shared (three
other agents' matrix runs were going, and up to ten of these TLC
processes ran at once), so the seconds are slower than the notes of
steps 101 and 109 (58 s and 128 s for A and C there; 110 s and 595 s
here, the same state counts). Wall seconds include 10 to 15 s of
translation. "checked" is TLC's count of states of the random runs up
to the counterexample.

    case                              exhaustive (this machine)             trace
    A  step 101, copy that takes a    23 636 distinct, 110 s TLC            304
       stream of any generation,
       `held`
    B  step 109, issue 32, left       196 362 distinct, 679 s TLC           706
       shard killed at any moment
    C  step 109, issue 33, two        66 148 distinct, 595 s TLC            920
       shards, shards 1 held

    case  runs / depth   seeds that found it   wall seconds (found)       states checked
    A     100 / 450      5 of 5                43, 49, 52, 59, 67         1 506 to 2 359
    A     1000 / 900     5 of 5                39, 53, 73, 88, 421        1 327 to 3 800
    B     100 / 1060     5 of 5                711, 722, 733, 735, 735    3 464 to 4 179
    C     100 / 1400     0 of 5                (none; stopped at 800 s)   about 1 350 (one seed that printed it)

(Depth is 1.5 times the trace length for A at 450 and B at 1060, 3
times for A at 900; C was run at 1.5 times only, 1400.)

What it says, and what it does not.

  * A is not a rare violation: every seed finds it in the first one to
    three runs of a search of 100 or 1000, with 1 300 to 3 800 states,
    against 23 636 for the full search. The wall time is 40 to 90 s,
    which is not cheaper than the full search by much (110 s on this
    machine), because the translation and TLC's start are most of it.
    One seed with depth 900 took 421 s with a similar count of states
    (3 800): the machine, not the seed, is the likely cause, not
    established.
  * B was found by all five seeds, but the numbers do not say how
    often: each took 690 to 715 s of TLC for 3 500 to 4 200 states,
    about the time of the full search (679 s), and TLC's output does not
    say in which run the violation was. A run of about 1 000 steps made
    of requests to Data in this scenario costs seconds a step on a
    loaded machine; the states checked say it was the third or fourth
    run at the most (about 1 000 states a run), so the hit rate is at
    least one in four, but this is inferred from the count, not
    printed. For B the random search is no cheaper than the full one.
  * C was not found: 0 of 5 seeds in 800 s of TLC. This is the case
    where random search failed to find a known violation. It is not
    evidence about the hit rate: the runs did not get far. One seed
    printed 1 350 states checked in the 800 s, i.e. about one run of
    1 400 steps; nothing is known of how many runs the others made. The
    full search finds it in 66 148 states and 595 s. The one outcome
    that can be said is that 100 runs of depth 1400 do not end in 800 s
    here, and that "no violation found" from such a search would have
    said nothing.
  * Not measured: 10 000 runs (no case finished 100 in the time), a
    run number at which a violation was found (TLC does not print it),
    depth below the trace length (a violation needs a run at least as
    long as its trace; 450 for A's 304 was enough).

## Step 111: Group across restarts and repairs

Four laws on Group (054b6cc, unmodified), each on a scenario of its
own and on a copy with one change that the law finds
(test/step111_group_laws_test.exs; fixtures group_two_halts.ex,
group_repair_paths.ex, group_ack_crash.ex). One law is new in
`GlaPlus.Laws`: `holders_alive/3` (`GlaPlus.Laws.Distributed.holders_alive/4`),
"every process an instance names as a holder is alive". The others are
`live_owner_kept/4` and a property of the fixture. Nothing in the
kernel, the compiler or `check.ex` was changed. Every pass below but
the one marked * is exhaustive within its bounds; the clock is `:quiet` and the
anti-entropy timer is held unless it says otherwise. TLC ran with four
workers on a machine whose load average was 60 to 670 from other
searches, so the seconds say little.

No fault was found in Group: the code as it is passes all four.

                                                    distinct   generated     TLC
    1. two halts, the code                            43 973     195 374    524 s
       ... a copy that keeps a gone node's rows       43 952     195 297    613 s  holders_alive/4
    2. journal path, the code                         98 488     534 022    898 s
       snapshot path, the code                       289 773   1 741 626  1 098 s
       ... a copy that does not reconcile a
           snapshot's contended claim, snapshot path 221 732   1 203 127    798 s  repaired_alike/1
           the same copy, journal path                98 488     534 022    154 s  pass
    3. one node, killed at any moment, the code       11 449      23 449     63 s
       ... a copy whose start drops the claims        10 797      22 310    177 s  live_owner_kept/5
    4. two nodes, killed and started, the code       122 645     501 464    263 s
       ... a copy whose new shard sends no probe         934       2 284     14 s  live_owner_kept/5
           the same, two anti-entropy turns a shard  868 824   2 983 221  1 060 s  pass*
       (two copies the law did not find, below)

(For a counterexample the numbers are those at which the search
stopped.)

### 1. Two halts of one node

Step 101 had "a node that stops twice" in what it did not check. The
scenario language has it already: `restart:` takes an entry for each
start, in their order (step 99 tested a node that starts twice on a
small program). Nothing was added for it.

The scenario (Fix.GroupTwoHalts, step 101's shards and clients): a and
b find each other; b's first client joins "room" and registers "k" at
1000; a stops b at 2000, starts it at 3000 and makes the link at 3500;
b2 starts its shard, joins and registers "k" at 4000; a reads at 4500
(b2 is the member and owns "k": what the second incarnation did reached
a); a stops b at 5000, starts it at 6000, links at 6500; b3 starts its
shard; a reads at 7500 and b3 at 7600. Every shard's generation has the
integer 1 (the case where the integer does not tell the incarnations
apart, step 101). A mailbox of 8, 8 timer fires, 4 spawns, 32 return
frames.

The law: `GlaPlus.Laws.holders_alive({Fix.GroupTwoHaltsProps, :holders},
a: :acl, b: :bcl3)`, the pids that a and b3 have as members of "room",
owner of "k" and claimants of "k" at the end are all alive; with
`checks: [:no_stale_incarnation]` (no pid of a stopped node in the
state or the tables of a living process) and the outcome. One outcome:
after the second halt neither node has anything for b or b2.

Teeth: step 101's copy that keeps the rows of a node that is gone
(replica.ex:1368), with this law alone (no outcome, no check by name):
counterexample. A first version of the scenario had no join; there the
same copy passed with the same states as the code (43 973 / 41 313):
the registration of the gone node is dropped anyway, because its claim
is purged and the projection is reconciled from the claims; only the
member of "room" stays. So the law sees what the holders function
reads, and the join is what makes this copy visible. The copy is not
specific to a second halt (step 101 found it with one); no change was
found that only a second halt shows, and none was looked for further.

### 2. Journal repair and snapshot repair as one law

Step 94's conflict across a partition (two shards, step 94's stubs):
the left client parts the nodes at 1000, registers "k" and joins
"room"; the right one does the same at 2000; the left one heals at
3000; both read at 4000. Each stream has two records made while apart.
After the heal each shard's cursor of the other's stream is gone (it
went with `nodedown`), so it asks for the stream from record 1. With
the default journal the records are sent from the journal; with
`replicated_oplog_max_entries: 1` the first record is pruned and a
snapshot is sent (`replica_repair/4`). The two scenarios differ in that
value only. The snapshot code is the code's own, as in step 97's
snapshot scenario (Fix.GroupRestartSnapshot.unstub/0; the worker of a
snapshot runs in the shard; snapshot.ex's `@max_frame_counter` is
1_000_000 in the copy both paths run on). A mailbox of 8, 32 return
frames, 1 spawn.

Which path was taken is counted, not inferred: two functions of Data
are replaced by the original with a count in the shard's process
dictionary, `Data.replica_records/5` (called only by `replica_repair/4`;
a run that is not empty is a journal repair sent) and
`Data.begin_replica_snapshot_install/4` (called only by
`commit_snapshot_transfer/5`). The left client reads both shards'
counts at the end. Journal scenario: each shard sent one journal run
and installed no snapshot, `{{0, 1}, {0, 1}}`. Snapshot scenario: each
installed one snapshot and sent no journal run, `{{1, 0}, {1, 0}}`. In
every run that ends (one outcome each).

The law (Fix.GroupRepairPathsProps.repaired_alike/1), with nothing in it
about the path: both clients came to their end; both shards have the
same claims of "k" and name the same owner, and each client read the
same; a client that was answered :ok was sent
`{:group_registry_conflict, "k", _}` if and only if it does not own "k"
("who was told it lost"); and "k" has an owner (both claimants are alive
and neither gave it up). Both paths pass, and end with the same answers
(the test compares them with one expected value): the right client, the
later time, owns "k" on both nodes, the left one was told.

This is not step 102's case. There the right node registered and then
unregistered "k", and the left process was sent the signal on the
journal path and kept "k" on the snapshot path (real nodes). The
scenario here has no unregistration; step 102's sequence was not put in
a model in this step.

Teeth: replica.ex:6153, in `reconcile_registry_snapshot_batch_rows/6`,
the contended claim of a snapshot is staged and its key not
reconciled: counterexample on the snapshot path. The same copy on the
journal path passes with the code's outcome and the code's numbers of
states (98 488 / 534 022): the change is on the snapshot path only, and
the law does not need to be told which path it is on.

### 3. An acknowledged registration survives a shard crash

One node, step 109's Data as a process of its own (registered
`:g_data`, owner of every table, `shared_ets: true`) and shard 0. The
client watches the shard, tells a killer it may kill, registers "k" and
then "j" (an exit of the call is caught and is the answer), waits for
the shard's end and starts one as the supervisor does, and reads the
owners when all is quiet. The killer kills the shard at any moment
after it was told: before either request, inside one (every use of a
table by the shard is a step, so between two writes of one request), or
after both. The stubs are step 109's issue-32 set with the shard's
start-up the code's own (journal repair and replay, projections and
monitors rebuilt). A mailbox of 12, 2 spawns, 32 return frames.

`ets_steps: :owner` is given, as asked, and adds nothing here: Data's
tables have no heir, so a write by their owner is no step of its own;
the kill between two writes of the shard is there through
`shared_ets` (step 108 says the same). Not measured without it.

The law: `live_owner_kept({Fix.GroupAckCrashProps, :acked},
{Fix.GroupAckCrashProps, :owner}, nil: {:cl, :here})`: every key whose
`register` was answered :ok is owned by the client at the end. Five
ends. A register answered with an exit can still be on the node (the
kill came after the writes and before the answer); one answered :ok is
there in every run.

Teeth: data.ex:745, in `repair_primary_replica_rows/2` (run at a shard's
start), every claim row is taken for one of an inactive cluster and
deleted; the rebuilt projection has no claim for "k" and drops it:
counterexample. This copy loses the registration at every start,
whatever the moment of the kill; it shows the law can fail, not that
the kill points matter.

### 4. After a shard restart replication comes back

Two nodes, each with its Data and shard 0, the right node started
100 ms after the left (step 109's `one_after_the_other`). At 1000 the
left client kills its shard, starts one at once and registers "k" as
soon as the new shard is there, while the new shard and the right one
find each other again (the new shard's `peer_connect`, the right one's
answer with "ready" false and its hello, the new shard's hello). At
3000 it reads the owner of "k" on both nodes. The anti-entropy timer is
held (`timer_budgets` 0), so no probe is repeated: what is checked is
that the handshake after a restart restores replication without a
retry, not the retry itself. A mailbox of 12, 2 spawns, 32 return
frames.

The law: `live_owner_kept` over both nodes, `left: {:lcl, :here},
right: {:lcl, :there}`: "k", answered :ok, is the client's on both. One
outcome.

Teeth: replica.ex:451, at the end of `init/1`, a shard that starts
sends no `peer_connect` to the nodes it is connected to. At the first
start nothing changes (the right shard, started later, is the one that
probes); the shard started again is the one that has to probe:
counterexample, the right node never has "k". With the anti-entropy
timer given four fires (two turns a shard; then it is started again
and the search is not exhaustive) the turn's `probe_replica_peers/1`
is the retry: the law holds (marked * in the table: a pass that is not
exhaustive, the runs past the fourth fire are cut). So the law reads
what the retry restores, and the code as it is does not need the retry
in this scenario: its new shard probes at its start. The code itself
was not run with turns (the search of the copy took 18 minutes; the
code's has not been tried).

Two copies tried first did not make the law fail, and are not tests:

  * replica.ex:1191, a probe with an epoch the shard has seen is a
    repeat whatever pid sent it: passes with the code's numbers
    (122 645 / 501 464). The right shard had never been probed by the
    left one (at the left shard's first start the right shard was not
    there), so it has no epoch of the left node to compare with.
  * replica.ex:1227, the hello answering a new probe is not forced (it
    goes only when none went to that node within 5 s): passes, with
    other states (27 994 distinct, 97 801 generated). Replication came
    back by the new shard's own hello and what the right shard answers
    it with; why the outcome is the same was not traced.

Did not finish: the same scenario with a right client that registers
"j" at 1000 and reads at 3000. TLC was stopped by its limit of 1300 s
at 299 498 distinct states (1 372 221 generated, depth 405, 15 309 on
the queue and growing). It is not a test; the scenario above is that
one without the right client.

### What was run and what was argued

Run: every number in the table, each once, on the machine as it was.
Argued from the source, not traced: that `Data.replica_records/5` and
`Data.begin_replica_snapshot_install/4` are called only where it says
(grep of replica.ex), that the cursor of a stream goes with `nodedown`
(step 101), that `ets_steps: :owner` adds no step to Data's tables (no
heir in data.ex), why the first version of item 1 did not find the
copy, and what each copy breaks. Nothing here ran on real nodes. Not
checked: step 102's withdrawn registration in a model, anti-entropy
turns after a restart (item 4's retry proper), a kill of Data, two
shards a node, the "ready" retry when a hello is lost.

## Step 115: three findings of a review in the kernel

A review of `babb484` (GPT) gave four ways to a wrong pass, each with a
script. All four were run here first and all four held. Three are in
the kernel and are below; the fourth, a law that does not apply because
a node's name is misspelt, is step 113.

### A receive with `after 0` gave up before all others: an end of a run was lost

Step 110's `GlaTimesOut` took the giving up of a receive with `after 0`
that has nothing to take before all other steps, where the process is
alone on its node (`GlaAlone`). It was the one reduction of step 110
that rested on an argument only ("the arrival can be put before the
step G that ends in the receive"), and the argument is wrong where G
read something that a process of the node changed after the read and
before it went quiet: `GlaAlone` holds when the receive is looked at,
and did not hold while G ran.

    alice (node a):  receive :ready; linked = links != []; poll with after 0
    bob   (node a):  link(alice); send(alice, :ready); ends
    carol (node b):  monitor(bob); on DOWN send(alice, {:put, :c})

    steps apart        136 distinct   4 ends   {true, :c} among them
    together, before   126 distinct   3 ends   {true, :c} missing: a law that forbids it passed
    together, now      136 distinct   4 ends

`GlaTimesOut` is taken out (the comment at `GlaFirst` says why, so it
is not built again the same way). The scenario is a control in
`test/step110_node_steps_test.exs` ("linked"). The other controls for
the receive that does not wait ("timeout", "beside", "late") stay: they
are controls of the steps together as a whole.

What this says about the rest of `node_steps: :together`: the steps
that are still taken first either read nothing another process writes
(a sleep that wakes, a local call of the kernel with `GlaAlone`), or
have what they read worked out again afterwards (`GlaDozes` with
`GlaDozeOk`). None of them reads the mailbox. It stays opt-in and
experimental; this was the second wrong pass found in it by a review
and not by its own tests.

The gain of step 110 without it is measured again below.

### `unique_integer` without `:positive` turned positive

Since step 103's repair the integers without `:positive` were `MinInt +
n`. With the default `min_int: -8` the ninth is `1`: positive, where
the BEAM's are negative for longer than a run lasts, and equal to one a
call with `:positive` gave. A program that asks for the sign got
another answer than on the BEAM in a check that passed.

Now a call whose integer would not be negative (without `:positive`),
or would be above `MaxInt` (with it), stops the run at the bound of
integers: `:inconclusive`, "integer bound exceeded at alice", as an
addition that leaves the bounds does. `test/step115_review_test.exs`;
step 103's "counts", which makes forty-nine integers, got `min_int:
-1000`.

Not done: integers of their own kind that are not numbers. They are
compared with numbers and counted with in programs (Group's
timestamps), so they stay integers with a bound that says when it is
left.

### A reason of the program's own taken for the kernel's

`Downed(p)` and `Unborn(p)` told a process that ended with its node, or
was not started, by its reason alone (`'$nodedown'`, `'$unborn'`).
`exit(:"$nodedown")` in a program was therefore no crash, on one node
without any stop of a node too. The kernel's two writes of these
reasons now carry a field of their own (`lc`), and the two predicates
ask for it. What a result shows is unchanged (`{:exit, :"$nodedown"}`).

The same pattern, looked at and left: `'$gla_int_overflow'` and
`'$gla_unsupported'` as reasons stop the run as inconclusive or
unsupported, so a program that raises them itself gets no pass from it.

### What step 110 buys without it

Distinct states with the steps together, run again on three of Group's
passes (the non-slow ones of `test/step98_group_three_nodes_test.exs`):

                              apart   step 105   step 110    now
    group_three_withdrawn    35 542     34 120     14 531   17 113
    group_three_line_join    30 789     27 393     11 512   13 328
    group_three_found        11 411      9 564      4 179    4 614

Not run again: join, line_conflict and apart_conflict. For the first
two, step 110's table of switches has the sleep's start alone at 8 556
and 49 547 (with `after 0`: 7 365 and 36 113); that switch was the
unsound ceiling of what is built, and the built one equalled its
ceiling in the one row where both were measured, so these are what to
expect and not what was seen. The numbers of "What it buys" in step 110
are those of the kernel before this step.

## Step 113: properties that cannot pass by a typo, and other hardening

A review named five problems. Each was first reproduced (or found not
to hold), then fixed with a test: test/step113_law_names_test.exs,
test/step113_harness_test.exs, and the real-node tests of step 101.

### A. A misspelt name in a law

Held. With `test/fixtures/dist_laws.ex` (two replicas that keep the
last set they were sent, so an addition can be lost), `finally:
[ends_linked([:left, :right]), converges({Fix.DistLaws, :items},
[{:left, :ra}, {:right, :rb}])]` is a counterexample, and with
`{:rigth, :rb}` it was an exhaustive pass: `:rigth` is no node, so it
has no link, the default `when: :linked` took the nodes for apart, and
the law said nothing. The same for a misspelt instance: with `:state`
every instance that is no server is `nil`, and nils agree.

Now `GlaPlus.Scenario.new/1` (so every check) goes through every entry
of `finally:`, `invariants:` and `observe:` that is a function of
`GlaPlus.Laws.Distributed` (whether written with `GlaPlus.Laws` or as
the tuple) and raises an `ArgumentError` that names the law, the bad
value and the names there are:

  * `ends_linked/1`: every node is a node of `nodes:`;
  * `converges/3`, `at_most_one/3`, `exactly_one/3`,
    `live_owner_kept/4`, `owners/3`, `holders_alive/3`: the node of
    every instance is a node of `nodes:` (in a scenario without
    `nodes:`, `nil`); an instance of `:state` is a server or a
    gen_statem (a client has no state in the view), one of `:result` is
    a process, and either is on the node it is listed under; an
    instance given to a function of the user that is an atom is taken
    for a process and checked the same way;
  * `partition_heals/3` already checked its nodes.

Custom instances. The review asked to "preserve custom instance
identifiers for custom observers". They were not lost: the instances
are arguments of the law and reach the function as they were written
(a tuple `{:replica, :ra}` is given as is; tested in the model, a pass
for the `:union` replicas and a counterexample for `:last`). What the
remark is about is the new check: an instance that is not an atom
(`{client, :left}` in step 94, `{:lcl, :there}` in step 111) is the
function's own identifier and is not checked; only atoms are taken for
names of processes. A function of the user that takes an atom that is
not a process (`left: :primary`) is refused now; none of the tests had
one.

A predicate that returns no boolean. Held: `at_most_one/3` counted an
instance only for `true`, so a predicate that returned `:leader` (the
role, not whether it is the leader) counted nothing, and two leaders
passed (exhaustive, reproduced with `Fix.DistLaws.role/2`). The choice:
the count raises (`:erlang.error({:not_a_boolean, pred, instance,
value})`) for anything but `true` or `false`. A law function that
raises is what the kernel already reports through `GlaPropOk`: the
check ends `:unsupported`, "the property function
GlaPlus.Laws.Distributed.at_most_one/4 raised: {:not_a_boolean,
{Fix.DistLaws, :role}, :la, :starting}", in `invariants:` and in
`finally:`. Returning a non-boolean from the law would have had the
same effect; the raise says which predicate and instance. The other
laws that take a function of the user either compare what it returns
(`converges/3`, the holder of `live_owner_kept/4`, any term is
meaningful) or take it apart (a list of claims, a list of holders: a
non-list ends in a function clause error, which is the same
`:unsupported`).

Keys outside the laws that name something, gone through one by one:

  * checked before: `keep_alive:`, `registered:`, `links:`, `bounds:`,
    `checks:`, `restart:` (its node; its processes are named like any
    other), `nodes:` (every process once), `replay:` (in
    `GlaPlus.Replay`); at the translation: `extra_steps_in:` (names
    that are no process), `timer_budgets:` (a place where no timer is
    started), `yield_after:` (a function the code does not call);
  * `stubs:` was not: a stub keyed by a function that does not exist
    (`{Mod, :fecth, 1}`, a wrong arity) replaced nothing, and the code
    ran the real function, without the failures or choices the stub
    was to bring, which can turn a counterexample into a pass. Now
    `GlaPlus.Check.run/1` refuses it before the translation, with the
    arities the function has. A stub of a function that exists and
    that this scenario's code does not call is still allowed (one map
    of stubs serves many scenarios in the tests);
  * `expect_exit:` is not checked by name: a misspelt name is written
    into the TLA+ as an undefined constant and TLC stops with an error,
    not a pass (run: `expect_exit: [alicee: :normal]` on the counter
    example is `:inconclusive`, "Unknown operator: `alicee'");
  * `skip_generic:` with a misspelt name skips nothing: stricter, not
    a pass;
  * `{:pid, name}` with an unknown name, and an invariant in TLA+ by a
    name that is not defined, stop TLC with an error, not a pass;
  * a misspelt function in a law (`{MyProps, :leadr?}`) reaches a
    function that is not defined: `:unsupported`.

### B. The real-node harness

Held, both. `GlaPlus.TwoNodes.run/5` and `GlaPlus.ThreeNodes.run/3`
started their peers before the `try` whose `after` stops them, so a
second or third peer that did not start left the first ones running
(until the caller ended: a `:peer` is linked to it). Now both start
their nodes in `GlaPlus.NodeRestarts.with_nodes/3`, which starts each
inside the cleanup; tested by that seam with a real peer and a second
start that raises (the first peer is no longer alive), and with two
that start (both stopped when the function returns). That `run/5` and
`run/3` use it is read, not tested by a peer that fails to start.

`GlaPlus.TwoNodes.norm/2` went through tuples and lists but not maps:
a pid in a map, a map key or a struct kept its real value, so a
real-node result with one could not equal the model's. Now maps are
gone through, keys and values, in the map's own order (structs are
maps). Improper lists and keyword lists were already handled (the tail
of a list goes through the same function). Tested with unit tests. A
map whose keys are pids is numbered in the order of the keys, which is
the order of the real pids: for such a map the numbering is not
necessarily the model's.

`GlaPlus.NodeRestarts` is named by nothing a user writes: it is
`@moduledoc false` now and out of the docs' groups; what it said about
`restart:` results is in the doc of `GlaPlus.TwoNodes.run/5`.

### C. Two checks with one name at once

Held. Reproduced with two tasks: the first prepares
`_gla/runs/NAME`, the second prepares the same name, and the first
reads the second's `MC.cfg` (`{"first", "second"}` written,
`{"second", "second"}` read). With two `Check.run/1` of the counter
example under one name, one of them did not even start: the two
compiled `examples/counter/counter.ex` at the same moment ("cannot
define module Example.Counter because it is currently being defined").

Now each run has a directory of its own, `_gla/runs/NAME.OSPID-N`, and
`_gla/runs/NAME` is a link to the latest (replaced by a rename, so it
is never missing); `GlaPlus.RunDir.latest/1` gives the link for a run
that is the latest, and `mix gla.check --replay` prints that path
(`_gla/runs/example_lost_update/replay.exs`, as before). The
directories of earlier runs of the name are deleted when a run
prepares, except those of a process of this VM that is alive and is
not the caller, and those of another OS process that is running
(`kill -0`): a process that checks one scenario again and again keeps
one directory, as it did. `GlaPlus.Loader.compile_file/1` compiles one
file at a time in the VM (a `:global` lock), since the compiler options
it sets are the VM's and two compilations of one file at once fail.
Tested: the two tasks, a process that prepares again, a run of a live
process kept and deleted after it ended, an OS pid that has ended, a
directory from before the links, and two checks of the counter example
at once under one name (a counterexample and a pass).

There was no `GLA_KEEP` or similar: a run's directory is kept until a
later run of the same name deletes it, as before, and found by
`_gla/runs/NAME` or the result's `dir`.

### D. The flaky real-node tests of step 101

The claim: the length of a stop or a start of a node is written to the
pauses file only when `:peer.stop`/`:peer.start` has returned, so a
client of another node whose moment comes during the stop goes on as
if the clocks had not stood still. That holds for the code, and it
matters where a client of a third node waits through a stop: in
`three` and `three_line`, c reads at 1600 and a stops b at 1000; if
the stop took more than 600 ms, c read while b was still being
stopped, before the stop on the model's timeline. Fixed: the pause is
written when it begins (`{began, :open}`, which counts as lasting until
now) and again when it ends, so a waiter whose moment comes during it
waits for the end.

It is not what made the two observed failures. Both are scenarios of
two nodes, where no client waits through a pause on another node: the
client that stops b is the one that pauses (and writes the pause before
its next wait), b's client ends with its node, and b2 starts its clock
after the start (a pause that began before a client started does not
count for it). And `parted` has no stop at all: its failure (a's first
read `{[:a], 1, nil, []}` where `{[:a, :b], 2, nil, []}` was due) is
b's join (1100 on b's clock) not on a by 1500 on a's. What can make
that under load is a step that takes longer than the time to the next
moment (b's start of Group at 100, which then pushes the join late),
or the two clocks starting apart (each client starts its clock when it
is sent `:go`, one after the other). Neither could be established from
the report. So instead of a longer sleep the run now says when it did
not follow the timeline: every client writes when its clock started,
and every moment that came more than 150 ms after it was due, to a
file beside the modules; when the real outcome is not the model's, the
test fails with those (which clock started when, which moments were
late) under the two outcomes. A failure under load then says whether
the run kept the scenario's timeline.

Step 104's issue 33 tests on real nodes do not have this pattern:
there is no pauses file and no client clock; the test process sleeps
fixed times against the lease (3000 ms) and the anti-entropy interval
(500 ms), and its holds must begin before the lease ends with about
one interval to spare. Under load, a peer that is late by more than
that ends the lease before the hold, which is a margin, not the race
above. Not changed.

### E. Docs and packaging

  * Results: `lib/gla_plus.ex`, `CHANGELOG.md` and the opening of the
    guide "What a result means" said four kinds; there are five with
    `:no_violation_found`. All say five now, and the changelog lists
    random search, the laws for several nodes, crash points and what
    this step adds (steps 105 to 113).
  * README: no test count (it was 1199; the non-slow suite was 1278 at
    babb484, and grows); `scripts/slow.sh` in its place.
  * `mix.exs`: `:compiler` in `extra_applications` (GlaPlus.Compiler,
    Loader, Census and Survey call `:cerl`, `:cerl_trees` and
    `:compile`); `Application.spec(:gla_plus, :applications)` lists it.
    `mix compile --warnings-as-errors`, `mix docs` and `mix hex.build`
    have no warnings (nothing was published).
  * Version `0.1.0-beta.1` in `mix.exs`, the changelog and the stubs
    guide.
  * `scripts/slow.sh`: the slow tests run as named groups (a file in
    one group), one after the other, each with its own limit (one to
    four hours, `SLOW_LIMIT` for all) and its own log under
    `_gla/slow/`, and one summary line a group (`ok`, `TIMEOUT`,
    `FAILED`, ExUnit's count, the log) on the terminal and in
    `_gla/slow/summary.log`. `scripts/slow.sh group97` runs a group
    again, `--from group98` resumes, `--list` shows them; a file with
    slow tests that is in no group is named on start. The slow suite
    was not run.

### What was run and what was argued

Run (Elixir 1.21-rc, OTP 28, the machine shared with other agents'
matrix runs): the two new test files (11 and 9 tests); the reproductions
above, each against the code before the change; the non-slow tests of
steps 0, 1, 4, 12, 23, 34, 36, 43, 45, 47, 49, 54, 56, 59, 64, 65, 70,
83, 87, 89, 90, 92, 94, 97, 98, 101, 102, 104, 106, 107, 108, 109, 111
and examples_distributed (366 tests, all passing: no existing scenario
is refused by the new checks, and every stub map of the tests names
functions that exist); step 101's real-node tests again after the
fixture's last change (15, passing). `mix compile --warnings-as-errors`,
`mix format --check-formatted`, `mix docs`, `mix hex.build`.

Argued, not tested: that `TwoNodes.run/5` and `ThreeNodes.run/3` stop
their first nodes when a later one fails to start (the seam
`with_nodes/3` is tested, the two callers are read); that the open
pause removes the race in `three` and `three_line` (no failure of them
was seen to reproduce); what made the two observed failures of step
101 (the new failure text will say whether the timeline was kept); the
issue 33 margin. Not run: the slow suite, other Elixir/OTP pairs.

## Step 114: a faster random search

Step 112 found the random search as slow as the full one (B: 711 to
735 s; C: nothing in 800 s, about 1 350 states). A review named three
causes in TLC's `SimulationWorker`. Each was taken as a hypothesis,
checked against the bytecode of TLC 2.19 (`javap -c` on the pinned
jar) and measured; two were built.

### How it was measured, and the machine

Run directories of the three cases were made once by `Check.run`
(scratch copies of the tests with `search:` added, as in step 112) and
TLC was then run on copies of them directly, one at a time, with the
project's JVM and flags (`/opt/homebrew/opt/openjdk@21`, `-Xss1g`,
`-XX:+UseParallelGC`, default heap), one worker unless said, the same
seeds. Before each run the 1-minute load was read and the run waited
(at most 3 to 10 minutes) for it to be below 8; the load is in the raw
log of every number below and was 5 to 9.5 for all of them but three
(C seed 2 of the first baseline at 12.8, C h12 seed 1 at 11.5, a
throughput run at 10.3: within the spread of the others). The machine
is shared: other agents' TLC runs were going throughout, and swap was
34.2 of 34.8 GB used at the start. "TLC s" is the wall time of the JVM,
including its start (parsing and the initial state): 8.1 s for A, 9.0
s for B, 10.7 s for C, measured with one run of depth 1.

Cases as in step 112: A step 101's copy that takes a stream of any
generation, `held` (trace 304, depth 450); B step 109 issue 32, the
left shard killed at any moment (trace 706, depth 1060); C step 109
issue 33, two shards, shards 1 held (trace 920, depth 1400); 100 runs.
For throughput the same scenarios without the violation (scratch, not
kept): A step 101 `held` with the code as it is, B issue 32 with no
kill, C issue 33 with the shards 1 held and the lease that ends
(`back_after_expiry`); all three pass exhaustively in their tests.

### First: step 112's times were the machine

Alone on the machine, with the settings of step 112, the three are
found in seconds:

    case   TLC s to the violation (seeds 1, 2, 3)   states checked    step 112
    A      10.2  12.6  13.7                         1 442 - 2 359     43 - 67 s wall
    B      14.2  15.0  15.8                         2 877 - 3 225     711 - 735 s TLC
    C      18.8  23.5  20.0                         4 794 - 5 435     not in 800 s

A second set at another hour (seeds 1 to 5, with TLC writing every
finished run to a file to count them): A 9.4 to 11.8 s, B 12.2 to
13.4 s, C 14.8 to 22.6 s; the violation was in the first run for 4 of
5 seeds of A, 4 of 5 of B and 5 of 5 of C, in the second for the rest.
So for these three, one worker and 100 runs, the search itself is 2
to 12 s; the rest is TLC's start. In step 112 up to ten of these JVMs
ran at once, each with a default heap of 7.3 GB on a machine of 32 GB:
that the slowness was the swapping that follows is inferred (the swap
was full when this step began), not measured. The first measurement
the step 112 numbers needed was this one.

### H1: one action, all successors computed, invariants on all

Held as a description of TLC, by the bytecode:
`SimulationWorker.randomNextStates` picks an action at random among
`tool.getActions()` and calls `getNextStates` for that action only;
if it has no successor it tries the others, stepping through the
array by a random prime, and returns null (a deadlock, if
`CHECK_DEADLOCK`) only when none has one. `simulateRandomTrace` then
checks `isGoodState`, every invariant and every implied action on
**every** successor of that action, and keeps one at random. And
`Tool.getActionsAppl` splits the next-state relation only at
`\/`, at `\E` over a set that can be evaluated without a state, and
through definitions and LET; `IF` is not split. GlaKernel's `Next` is
`LET ... IN IF ... THEN ... ELSE ...`: one action (every step of a
trace is labelled `<Next line 3263 ...>`). So a disabled pick does not
end the trace: the proposal is not wrong on that account.

What it costs was smaller than the reviewer expected: the states have
few successors. Two runs of the full depth (no violation, no
constraint; 900, 2 120 and 2 800 steps) checked 1.9, 1.2 and 1.3
successors a step with `Next`, and 1.5, 1.0 and 1.0 with the actions
apart. In the violating runs of B and C there are 4 to 5 a step either
way (the killer's choice, timers: inside one action). A profile (JFR,
C's control, 10 runs) has 82 % of the samples in the simulation loop:
74 % in `getNextStates`, 8 % in the invariants.

Built: `GlaSimNext` in GlaKernel.tla, after `Next`: the same relation
with the IF and LocalStep's conjunction distributed over GlaAllSteps'
disjunction (the overflow of pg's mailboxes; one action for each
process of Procs, with all of its kinds of step; one for each kind of
step of the system: Reap, LateDown, timers, PgForget, GlForget,
RgForget, ConnectPending, GnDeliver, GnExchange, GnResolved, GnDown,
Tick, TimerStall, CallStall, Stutter, PgDeliver). Every step of `Next`
is a step of `GlaSimNext` from the same state and the other way round:
by distribution, with `KernelStep` = `GlaAllSteps /\ gla_turn' = 0 /\
gla_doze' = ...` because `GlaNodeSteps` is FALSE in a random search
(`Scenario.node_steps?/1` is false for one; MC now has `ASSUME
~GlaNodeSteps` as well, so a model that broke that would not run).
`node_steps: :together` stays as it was: taken apart in a random
search. LocalStep's writes of pgNet and lifecycle became `GlaStepAfter`
so that the two use one text; the list of steps is GlaAllSteps' own,
which `test/step114_random_speed_test.exs` compares. What changes is
the chance of a schedule: uniform over the actions that have a step
(about), then over that action's successors, where it was uniform over
all successors.

    the same 2 runs of full depth, TLC's search s / states checked
    case   Next                         GlaSimNext
    A      4  6  5 / 1 703 - 1 720      3  4  5 / 1 364 - 1 369
    B      6  5  6 / 2 459 - 2 502      4  5  4 / 2 169
    C      8  7  7 / 3 664 - 3 731      5  5  5 / 2 909 - 2 912

(seconds from TLC's "Starting" to its "Finished", whole seconds.)
How often a run finds the violation: for A it went down (runs before
the one that found it, seeds 1 to 5: 0 1 0 0 0 with `Next`, 1 0 1 2 1
apart); for B (0 0 1 0 0 against 0 0 0 1 0) and C (all in the first
run both ways) it did not change.

### H2: a finished run stutters to the depth

Held. `Stutter` (Terminal and Settled, or a halt) stays enabled, and
TLC takes a step until the depth: every one evaluates Next and every
invariant, the `finally:` laws among them, on the same state. The
order the fix needs is in the bytecode: the successors of the chosen
action are checked (invariants, implied actions) at offsets 151 to
507 of `simulateRandomTrace`; the one kept is then tested with
`isInModel` (the constraints) and `isInActions`, and a false ends the
trace after it has been added to it (offsets 510 to 584, and 93 to 97
on the next turn). A state that fails the constraint has had its
invariants checked; a state with no successor is found deadlocked only
when it is expanded, so the constraint must be true there.

Built: `GlaSimGoOn`, the constraint of a random search:
`~((Terminal /\ Settled) \/ halt # <<>>) \/ ENABLED (Next /\ vars' #
vars)`: false only where the stutter is enabled and nothing else is
(a timer that can still fire, or anything else, keeps the run going).
A deadlocked state has no stutter, so it is true there. ENABLED is
evaluated only in states that are Terminal and Settled or halted.

Tests (`test/step114_random_speed_test.exs`, all with both fixes, the
default now): the lost update of step 65 as a `finally:` law, which
only the end state of a run violates, is found with seeds 1, 2 and 3
(and the trace is formatted, steps numbered without gaps); the
repaired client is `:no_violation_found` with seeds 1, 2 and 3 and its
30 runs of depth 300 check fewer than a quarter of 9 000 states; a
deadlock (step 106's `random_stuck`, depth 400) is reported as one.
Step 106's tests pass unchanged (the trace that replays on the BEAM,
the same seed giving the same trace, overflow inconclusive, the
refusals).

### Both: 10 runs of full depth, the scenarios without the violation

    TLC s (seeds 1, 2, 3)          states checked
    case   Next      + GlaSimGoOn    + GlaSimNext (both)
    A      16.7 18.9 19.6   15.5 16.9 16.2   14.3 11.0 13.6     8 553 -> 5 405 -> 3 669
    B      22.9 24.3 20.8   19.5 18.2 19.6   13.8 13.8 17.4    12 460 -> 7 616 -> 6 005
    C      31.1 31.0 30.9   25.1 25.8 25.9   18.1 18.2 18.4    18 462 -> 13 394 -> 9 424

Without TLC's start (8 to 11 s) the search of C went from about 20 s
to about 7.5 s, B from about 14 to 6, A from about 10 to 4: 2 to 2.7
times. The JFR samples in the simulation loop of C went from 1 354 to
598.

On the three violations, found in the first run or nearly, nothing
changes that the start does not hide (paired runs at one hour, TLC s,
seeds 1 to 3): A 9.7 10.6 10.6 before, 10.6 9.4 10.1 after; B 12.6
13.0 12.9 / 12.3 12.1 12.7; C 15.9 18.1 16.7 / 14.6 19.1 18.1.

### H3: deep comparison in GlaSimNormalize; TLCEval in Filed

Not held. Measured on C's control with both fixes, 10 runs of 1400:

    GlaSimNormalize   TLCEval around Filed's maps   TLC s (seeds 1, 2, 3)
    yes               no  (as it is)                18.1 18.2 18.4
    yes               yes                           23.2 22.2 20.3
    no                yes                           25.5 20.7 20.0
    no                no                            23 states in 300 s (stopped)

TLCEval around `Filed` alone is enough to keep the runs from slowing
down (step 106's closures), but it is not faster than the comparison,
and the two together are slower. In the profile the comparison
(`equals` under an invariant) is 3 % of the samples. Dropped: the
kernel's Filed is unchanged, so the full search is untouched by this
step but for LocalStep's text (`GlaStepAfter`, the same conjuncts).
That was checked: the 49 checks of `test/step105_node_steps_test.exs`
and `test/step107_distributed_laws_test.exs` give the same verdicts and
the same generated and distinct states (GLA_STATES) with the kernel of
before (GLA_PRIV) and after; their TLC time was 146.7 s before and
153.8 s after, at loads of 8 to 10, which is within what the machine
varies by (not shown to be equal).

### Workers

Four workers instead of one, with both fixes, 100 runs: A 10.4 9.7
10.0, B 13.7 13.3 12.8, C 15.9 15.3 14.9 TLC s, with four times the
states checked. Where the first run finds the violation more workers
only do more of the same; where a violation needs many runs they
would help, but none of these does and it was not measured. The
default stays one worker, the one with which a seed gives the same
runs again.

### What was run and what was argued

Run: everything in the tables, once per seed. End to end through
`Check.run` with the change: the three controls give
`:no_violation_found` with 20 runs of depth 1400 for seeds 1, 2 and 3
(no pass, no violation); the three cases give their counterexample,
formatted as before ("found by a random search ..."), seed 1, 100
runs: A 1 672 states checked, B 2 735, C 4 355. Their whole times
(GLA_TIMING) were 21.7, 34.2 and 53.1 s, of which TLC as `Check` counts
it 17.2, 28.8 and 47.5 s, against 10 to 19 s of the JVM alone: the rest
is reading and parsing TLC's output, which for C is a trace of 920
states of about 2 000 lines each. That is now the largest part of a
random search that finds its violation in the first run; where in the
reading it goes was not measured and nothing was changed there. Read from the bytecode: the action choice, the order of
the checks and the constraint, the splitting of Next. Argued, not
checked by a tool: that GlaSimNext and Next have the same steps (by
distribution, and the test that compares the lists of actions);
that the cause of step 112's times was swapping. Not measured: a
violation that needs many runs (none of the three does, here), more
seeds than three or five, `node_steps: :together` (refused as before).

## Step 116: cover, what a scenario must reach

A law can pass because what it is about never happened in any run:
the retry was never made, the partition never came, the kill never
landed between two writes. Step 111 had one (a "ready" retry law on a
scenario whose new shard probes at its start and needs no retry) and
counted the repair paths by hand with counters in the process
dictionary. `cover:` says it in the scenario.

    cover: [
      Laws.covers_partition(:left, :right),        # some state
      {Props, :snapshot_installed, [:left]},       # with arguments
      retry: {Props, :retried}                     # a name for the report
    ],
    cover_finally: [healed: {Props, :healed}]      # some end of a run

### The design as built

  * An entry is a predicate of the view, written as an entry of
    `invariants:` or `finally:` is (`{M, :f}` or `{M, :f, args}`), or
    `{name, law}` for a name of its own (so a keyword list works). The
    name is otherwise the function and its arguments as text
    (`"Props.snapshot_installed(:left)"`). Two entries of one name are
    an `ArgumentError`.
  * Both forms were cheap, so both are there: `cover:` needs some
    reachable state in which the predicate is true, `cover_finally:`
    some end of a run (the states where `finally:` is asked: no halt,
    `Ended`). One key with an option was the other choice; two keys say
    it as `invariants:` and `finally:` do.
  * Compiled like the other Elixir functions of the view: one more
    `GlaPV<i>`, among `Scenario.elixir_props/1` after the functions of
    `refines:` and before `observe:` (which has to stay last). For each
    entry one invariant, `GlaPropOk<i>`: anything but `true` or `false`
    is a violation that prints `GLA_PROP` (the error of a law, step
    113's path: `:unsupported` with what it returned or raised), and
    the first state that makes it true prints `GLA_COVER_<i>`, once, as
    the success probe does: a TLC register (10 + i) says it was printed.
    TLC stops at `TLCGet` of a register nobody set, so the run that
    checks the properties starts from `GlaCoverInit == Init /\
    TLCSet(10 + i, FALSE) ...` (`INIT` of `MC.cfg`; the kernel's `Init`
    sets 1 to 4). Nothing in `GlaKernel.tla` changed; `RunDir.cfg` takes
    `init:` and `deadlock: false`.
  * The predicate is evaluated in every state it is asked in, also
    after the entry was reached: a predicate that raises after it was
    true stops the check as unsupported (tested). Asking `TLCGet` first
    would have made a reached entry free and left a raise later unseen;
    as for laws, a predicate that cannot be evaluated is an error
    wherever it is.
  * The result: `cover`, for each entry `%{name, at, status, config}`.
    The status comes from the run that checked the properties: printed
    `GLA_COVER_<i>` is `:reached`; else, when that run went through
    every state (`:no_error`, exhaustive search), `:not_reached`, or
    `:not_reached_within_bounds` when a bound cut it (the same three
    signals as a pass that is not exhaustive); else `:not_known` (it
    stopped at a counterexample, an unsupported step, a bound, a time
    limit, or it was a random search).
  * The outcome: a result that would have been `:pass` (exhaustive or
    not) with an entry not reached is `:not_covered`, `NOT COVERED
    <which, and where>: not a pass`. Every other kind stays: a
    counterexample is reported with the entries as far as they are
    known, and does not become anything else. It is applied after
    `:one_outcome` has had its turn, so two outcomes are still a
    counterexample (tested: the lost update of the counter example, an
    entry that is never true, `one_outcome` with the entry
    `:not_reached`). Every place that lists the kinds says six now:
    `Check`'s moduledoc and type, `lib/gla_plus.ex`, the guide "What a
    result means", `mix gla.check` (exit status 2, as the other results
    that are no pass and no counterexample), `Laws.check!/2` (takes
    `:pass` only, as before: its doc names it), the changelog.
  * A random search: an entry a run reached is `:reached`; one no run
    reached is `:not_known`, and the result's `limits` say that it
    says nothing about the runs not made. The kind stays
    `:no_violation_found`.
  * A misspelt function: `Check.run/1` raises before the translation,
    with the arities the function has, as for a stub (step 113). Without
    it a misspelt function was `:unsupported` (the call reaches no
    function), which is no pass either, but says less.
  * `node_steps: :together`: `cover:` is a property of every state, so
    `Scenario.node_steps?/1` is false with it, as for `invariants:`.
    `cover_finally:` looks at the ends of runs, which `:together` keeps
    (the argument in GlaKernel.tla), and leaves it on (tested: the
    assumption is there and the entry is reached).
  * A witness for a reached entry: the check writes `cover_<i>.cfg` in
    the run's directory (its only invariant `GlaCoverNot<i>`, violated
    in a state where the predicate is true; no deadlock check) and
    `GlaPlus.Check.cover_witness(result, name)` runs TLC on it when
    asked, a BFS that stops at the first such state, so the trace is a
    shortest one. For a random search it is the simulation again with
    the seed of the result. It is not made by the check: on the
    scenario measured below, a witness for an entry reached at an end of
    a run cost two thirds of the check itself. A later run of the same
    name deletes the directory; the function says so.
  * In `GlaPlus.Laws`: `covers_partition(a, b)` (both nodes up, no link
    between them in `view.links`) and `covers_node_down(node)`
    (`view.down`). Their nodes are checked as step 113 checks the
    laws'. A `covers_restart(node)` was not given: the view has no
    history, and that a node started again is not in one state (a
    predicate of the processes of `restart:` can say it; their names
    are the scenario's, not the law's).

### Departures from the target

None in the form of an entry. Added: `cover_finally:` beside `cover:`
(the target allowed either); the status `:not_known`, needed for a
counterexample and for a random search beside the reached and the two
"not reached"; the witness on demand rather than in every check (the
cost below). `covers_restart` is not there (above).

### Cost

The partition scenario of step 107 that passes (`:repair` replicas, one
addition, `partition_heals`; 14 049 distinct states, 102 811
generated), three times each, one worker, on a machine with a load
average of 10 to 22 from other work:

                                         TLC (s)
    no cover                             8.9   9.0   9.5
    cover: partition, cover_finally:     9.3   9.6   9.8
      healed (both reached)
    cover: one entry never true          9.0   9.3   9.6
      (NOT COVERED)
    cover_witness partition (1 step)     2.2   2.2   2.5
    cover_witness healed (14 steps)      6.2   6.6   6.8

One run of TLC in each case (the cover rides on the run that checks the
properties), the same states, and about 5 % more time: within the
noise of this machine for one entry. The witness of an entry reached
early is TLC's start; one reached at an end of a run is most of a BFS.

### Tests

test/step116_cover_test.exs (14 tests; fixture test/fixtures/cover.ex,
a counter that is busy between a bump and the rest after it): reached,
with a witness; not reached on what would be a pass (`:not_covered`,
and the same scenario without the entry passes, and `Laws.check!`
raises); true only in a state between (`cover:` reached, the same
predicate in `cover_finally:` not); a pass cut by a bound (a timer
that may not fire) with an entry not reached (`:not_covered`, not
exhaustive, `:not_reached_within_bounds`); with a counterexample (the reached
entry reached, the other not known); with `:one_outcome`; a predicate
that raises after it was reached; a non-boolean; a misspelt function
and a wrong arity (`ArgumentError`); entries that are no functions and
two of one name; the nodes of the Laws entries; a random search (the
reached entry reached, the other not known, the witness from the
seed); `node_steps: :together` with `cover:` (taken apart) and with
`cover_finally:` (kept together).

test/step107_distributed_laws_test.exs: the passing partition scenario
covers `covers_partition(:left, :right)` and `cover_finally: healed`
(the process of `partition_heals` returned: it cut and healed), both
reached; and a new test: the law that finds the lost addition with a
partition passes without the cutting process (no link went, the sets
agree), and with `cover: [covers_partition(:left, :right)]` the same
check is `:not_covered`. The scenarios of step 111 are unchanged (their
tests are slow).

### What was run and what was argued

Run (Elixir 1.21-rc, OTP 28): the new tests; steps 0, 106, 107 and
113's tests (73 with the new ones, passing); the cost table;
`mix format --check-formatted`, `mix compile --warnings-as-errors`,
`mix dialyzer`.
Argued, not tested: that a TLC register set in `GlaCoverInit` is seen
by every worker (tried by hand on a small module with four workers, as
the kernel's own probes already rely on it); that `cover_finally:`
under `node_steps: :together` sees every end the steps apart would
(the argument for `finally:`); that the witness of a random search
finds the same run (the same seed and the same steps, but the
invariants checked differ, which TLC does not draw random numbers
for: not established for every TLC; the test checks only that a
trace comes back). Not run: the slow tests, other Elixir/OTP pairs.
`mix dialyzer` passes (it did not at first: `Scenario.new/1` called the
specced `covers/1` on a struct it had not checked yet, so Dialyzer took
its fields for checked and called the checks after it dead; new/1 uses
a private function now).

## Step 117: GenServer.call to another node

A call to a process of another node stopped a check ("remote
synchronous calls are not modelled"). It is modelled now, with the
monitors and the messages on their way that the kernel had.

### The BEAM, as read

`gen.erl` of stdlib 7.3 (OTP 28.5.0.1), `do_call/4`, the clause for a
process that is not local or a call with a time:

    Mref = erlang:monitor(process, Process, [{alias, demonitor}]),
    Tag = [alias | Mref],
    erlang:send(Process, {Label, {self(), Tag}, Request}, [noconnect]),
    receive
        {[alias | Mref], Reply} -> erlang:demonitor(Mref, [flush]), {ok, Reply};
        {'DOWN', Mref, _, _, noconnection} -> exit({nodedown, get_node(Process)});
        {'DOWN', Mref, _, _, Reason} -> exit(Reason)
    after Timeout ->
        erlang:demonitor(Mref, [flush]),
        receive {[alias | Mref], Reply} -> {ok, Reply}
        after 0 -> exit(timeout)
        end
    end.

- The monitor makes the link when there is none (auto-connect); the
  request is sent with `noconnect`, over that link or not at all.
- The reference of the monitor is an alias of the caller for as long as
  the monitor is there: the `DOWN` message ends it, and so does
  `demonitor`. `gen:reply/2` sends to the alias, with an ordinary send
  (which makes a link). A reply to an alias that has ended is dropped by
  the caller's node.
- `GenServer.call/3` (Elixir 1.21.0-rc.0) looks the server up first:
  `{name, node}` of another node is left as it is, a `:global` name
  becomes its pid; and wraps the exit: `{reason, {GenServer, :call,
  [server, request, timeout]}}`. So: `{{:nodedown, node}, _}`,
  `{:noproc, _}`, `{:timeout, _}`, `{reason_of_the_server, _}`.
- The request is not taken back by anything: after `nodedown` and after
  a timeout the server handles it if it has arrived.

### The model

All in `priv/tla/GlaKernel.tla`; no new variable, no new field of
`sys`, nothing new in the generated code (the hand-written models of
`test/hand_models` are unchanged).

- **The call** (`FarTarget`, `FarCall`, the clause of `ApplyOutcome`
  for a call): the address says that it goes to another node (a pid of
  another node, `{Name, Node}` with another node, a `:global` name
  whose process is on another node). The caller's step makes the
  monitor by the kernel's own `monitor` (`SysCall`, with `[alias:
  :demonitor]`: `sys.mons`, `sys.als`, the dial, `noconnection` when
  there is no link and none is made, `noproc` by `LateDown` for a
  server that is gone) and puts the request into `sys.doomed` as a
  `"mail"` signal after those of the caller to the server that are on
  their way. The caller waits (`wait.far` has the node). Nothing of the
  server's node is read except what a send and a monitor read already.
- **The request arrives** (`Reap`, unchanged): the `[k |-> "call"]`
  entry goes into the server's mailbox; `Disconnect` and `NodeDown`
  take it away with the other mail between the two nodes.
- **The server's step** (`Receive`, unchanged): `handle_call/3` with
  `from = {pid, [alias | ref]}`.
- **The reply** (`FarReplies`, `FarReplied` in `Apply`): a reply for a
  caller on another node is a `"mail"` signal, with a dial, after the
  signals of the server to the caller that are on their way (a `DOWN`
  that `Disconnect` made is one of them, so it arrives first). The
  places that put a reply into a mailbox leave such a reply out: the
  return of `handle_call/3`, `{stop, Reason, Reply, State}` (after
  `terminate/2` when there is one), `GenServer.reply/2`.
- **The reply arrives** (`Reap`, `FarReplyLands`): it is the caller's
  if the call's alias is still in `sys.als`; else it is dropped. The
  alias ends where the kernel ended a `[alias: :demonitor]` already:
  when the `DOWN` arrives (`Reap`, `Bury`, `LateDown`), and with the
  node (`NodeDown`).
- **The caller goes on**: `Resume` takes the reply (and takes the
  monitor, its alias and a `DOWN` that has arrived away: `demonitor(Mref,
  [flush])`); `CallerDown` takes the `DOWN` message when no reply is in
  the mailbox (`CallGone`) and the call exits with the message's reason,
  `{nodedown, Node}` for `noconnection`; `CallTimeout` as before, and
  takes the monitor away. `Resume` and `CallTimeout` wait while a `DOWN`
  of the call is on its way to the caller (as the kernel's `demonitor`
  does), so that none arrives after the monitor is gone.

Three things are schedulable apart: the request's arrival, the
server's step, the reply's arrival (and, before the first, the link
being made). `GenServer.cast` to another node was modelled already (a
message on its way); it is in the tests now.

A consequence for a call written out by hand (`send(pid,
{:"$gen_call", {self(), ref}, request})`, which the kernel takes for a
call: `AsCall`) to a server on another node: its reply was put into the
caller's mailbox in the server's step; it is a message on its way now.

A call to another node does not wait for the caller's earlier messages
to the server to arrive (a call on one node does, `Between`): it is a
signal behind them, and one link that goes can take them all.

### Each outcome, and whether real nodes showed it

`test/step117_remote_call_test.exs`, fixture
`test/fixtures/remote_call.ex`: alice on the left node, bob on the
right; bob starts the counter and sends alice its pid; the same
functions run in the model and on two `:peer` nodes
(`GlaPlus.TwoNodes`), three times each in the test. "One outcome": the
model has exactly this one and the nodes showed it every time.

| program | outcome | model | real nodes |
|---|---|---|---|
| `asks` (pid), `asks_name` (`{:counter, node}`), `asks_global` (`{:global, :counter}`) | `{:ok, 1}`, counter 1 | one outcome | yes |
| `asks_nobody`: `{:nobody, node}`; `:boom` (`{:stop, :boom, n}`); the pid again | `:noproc`, `:boom`, `:noproc` | one outcome | yes |
| `asks_gate`: `:gen_statem.call` to a `gen_statem` that answers with `:gen_statem.reply/2`; then to `{:nobody, node}` | `1`, then `{:noproc, {:gen_statem, :call, _}}` | one outcome | yes |
| `asks_cut`: `handle_call` takes the link away and replies | `{:nodedown, :right}`, counter 1, no reply in the mailbox afterwards | one outcome | yes |
| `asks_again`: the same, and the caller asks again | `{:nodedown, :right}`, then `{:ok, 2}`, counter 2 | one outcome | yes |
| `asks_halt`: `handle_call` has a process of the caller's node stop the server's node; then a call to the pid and one to the name while it is down | three times `{:nodedown, :right}` | one outcome | yes |
| `asks_late`: timeout 10, the server replies at 100 (`clock: :quiet`) | `:timeout`, nothing in the mailbox at 300, counter 1 | one outcome | yes |
| `casts`: to the pid and to `{name, node}` | counter 2 | one outcome | yes |
| `asks_race`, `asks_raced`: the link goes at any moment of the call | `{:ok, 1}`/1; `nodedown`/0; `nodedown`/1 | exactly these three | a race, see below |
| `asks_soon`: timeout 50, no clock | `{:ok, 1}`/1; `:timeout`/0; `:timeout`/1; never a reply in the mailbox | exactly these three | only `{:ok, 1}` (the time never ran out) |
| `asks_apart` with `auto_connect: false` | `nodedown`, counter 0 | one outcome | model only |
| the same with `async_signals: true` (`asks`, `asks_nobody`, `asks_cut`) | as above | one outcome | model only (the option has no counterpart to switch on) |

The race, on real nodes, outside the test (`TwoNodes.run`, 70 runs):
`asks_raced` as it is in the fixture, 40 runs: 36 `{:ok, 1}`/1 and 4
`nodedown`/0. An earlier version of the program (without the
acknowledgement before the disconnect), 30 runs: 18 `{:ok, 1}`/1, 1
`nodedown`/0, 2 `nodedown`/1, and 9 in which neither side finished
(in that version the message with the server's pid is on its way when
the link goes; it was not run in the model, and the acknowledgement is
there since). `asks_race` (the caller's node takes the link away): 33
of 33 `{:ok, 1}`/1; the disconnect was always first there. So each of the
three outcomes was seen on real nodes, `nodedown` with nothing counted
five times; it cannot be told from outside whether the request was
lost on its way or not sent.

The scenario asked for, with a property of its own in the test: a
counter on the right node, a caller that asks again after `nodedown`, a
process that takes the link away at any moment, and the invariant "the
counter is at most 1": a counterexample. A caller that does not ask
again: a pass (exhaustive, default bounds). `examples/retry` is the
same with a ledger, and is in the guide: a counterexample of
`at_most_once/1` with a trace of 11 steps (524 states generated, 180
distinct), and
a pass with a request id (719, 207).

### `node_steps: :together`

No new rule for a step that goes first. `GlaNodeStepsOk` has one more
conjunct: no process waits in a call to another node. Every such call
leaves the caller in that state (also when there is no link, or no
server: the caller waits for the `DOWN`), so a run with one fails the
invariant and the check is done again with the steps apart, as for a
link between processes of two nodes. The test compares the two for
`asks_race`: the first attempt is given up for `GlaNodeStepsOk`, and
the verdict, the ends of runs and the number of distinct states are
those of the check with the steps apart.

### Controls

The kernel of before (`GLA_PRIV`, the files of `97ecfd3`) and the one
of this step, the same tests, `GLA_STATES` compared line by line (the
checks of generated programs, whose names are random, as a multiset):

- One node, ten test files with calls (steps 1, 2, 3, 15, 26, 28, 37,
  66, 76, 95; 111 tests): 130 checks, the same verdict and the same
  generated and distinct states in every one (42 135 and 17 855 in
  all; 86 passes, 18 counterexamples, 24 inconclusive, 2 unsupported).
- Two and three nodes (steps 83, 96, 99, 105, 107, 110; 105 tests):
  129 checks, the same in every one (1 293 088 and 249 357 in all; 56
  passes, 59 counterexamples, 14 unsupported). Step 96's check that a
  call to another node stops the check is taken out of the test (in
  both runs). None of these programs has a call to another node or a
  reply to one, so this says that nothing else moved, and no more.

On one node nothing of the change is reached: `FarTarget` is none
without nodes, and the places that send a reply ask `Remote` first,
which is false. Not measured: time.

### What is argued only

- **The monitor is there at once** (without `async_signals`), where on
  the BEAM it is a signal that arrives. The difference could show as
  `noproc` instead of the server's reason, when the server ends after
  the call was made and before the monitor arrived. Such an end is not
  caused by the call (the monitor is before the request among the
  caller's signals to the server, and the caller does nothing else
  while it waits), so the run in which the server ended before the call
  was made has the same steps of every process, and there the model
  gives `noproc`. With `async_signals` the monitor is a signal (three
  programs run that way, model only).
- **A name of another node is looked up when the call is made**, as for
  a send and a monitor since step 83; on the BEAM, when the request
  arrives. A server that takes the name while the request is on its
  way is found on the BEAM and not in the model (`noproc`). This is a
  behaviour the model does not have; the result lists it among its
  assumptions. Not changed here: it is the kernel's rule for every
  address by name between nodes.
- **After a link went, the caller's `DOWN` is before a reply that comes
  over a new link.** The model has it by the order of the server's
  signals to the caller. On real nodes `asks_cut` and `asks_again`
  showed it every time (the caller's node has to give up the old link
  before it takes the new one); it was not forced the other way round.
- **`Resume` and `CallTimeout` wait for a `DOWN` that is on its way.**
  No outcome is lost: the `DOWN` arrives without any other step (the
  link is made first if one is being made), behind the reply, and
  `Resume` takes the reply then; a timeout before the link went is
  another order of the same steps.
- **`noconnect`**: that the request is not sent when the monitor found
  no link was read in `gen.erl`, and is in the model for `auto_connect:
  false` only, which the harness's nodes do not have.
- `nodedown` with nothing counted, on real nodes: seen, but which of
  "lost on its way" and "not sent" it was is not known.

### What is still unsupported, or not looked at

- A `gen_statem` that answers a caller on another node with a `{:reply,
  from, value}` action: stops the check (the kernel puts those replies
  into mailboxes in `Return` and `SmFlush`; making them messages on
  their way is the same change at three more places and was not done).
  `:gen_statem.reply/2` and `GenServer.reply/2` are modelled, and so is
  `:gen_statem.call` (in stdlib 5.2 to 7.3 it is `gen:call` and
  nothing else).
- `GenServer.multi_call`, `abcast`, `:erpc`, `:rpc`, `Node.spawn`,
  `GenServer.start` on another node: as before, calls the model does
  not have.
- `GenServer.stop/1` and `Process.exit/2` across nodes: as before.
- `:gen_server.send_request/2` to another node: Elixir code of the
  prelude over the kernel's monitor and send; its reply is a message
  on its way now. Not run here, in the model or on real nodes.
- Three nodes: nothing in the change depends on the number of nodes,
  and step 96's check that a call stops the check there is taken out;
  no program with a call was run on three nodes, in the model or on
  real ones.
- Found while reading, and not changed: a `monitor` (and `link`,
  `exit`) of a process of another node waits until the caller's earlier
  messages to that process have arrived (`Between(p, q) = {}` in
  `Apply`). A program that sends `:m1` to a process of the other node
  and then monitors it, while a third process takes the link away, has
  three ends in the model: the monitor says nothing and `:m1` arrived or
  not, or it says `noconnection` and `:m1` arrived. "`noconnection` and
  `:m1` lost" (both on their way when the link goes) has no run, though
  the BEAM's signals allow it. That is argued and not seen: twenty runs
  on real nodes all gave `noconnection` with `:m1` arrived. A call to
  another node does not wait (above), so the request and what was sent
  before it can be lost together.

## Step 118: a gen_statem's reply actions to a caller on another node

Step 117 stopped the check there. Now a reply of a `{:reply, from, v}`
action to a caller on another node goes on its way like the reply of a
GenServer (`FarSent`, a `"mail"` signal in `sys.doomed`): the first
with the callback's return, further ones in the steps of their own they
already had (`SmFlush`), and those before a bad action with the step
that ends the process. A reply that finds the nodes apart is lost.
Nothing changes on one node (`Near` and `FarSent` do nothing without
nodes; `SmReps` is the code that was in `ApplyOutcome`, moved).

Found on the way, and wrong since step 117: a further reply to a call
that had already returned landed in the caller's mailbox. The call's
alias ends with the call (`demonitor(Mref, [flush])`, alias mode
`demonitor`), so the BEAM drops it; only a reply that was in the
mailbox before that stays, as the message `{[:alias | Ref], Reply}`.
The reference of a call to another node is now in `sys.late` from the
moment the call returns. This could be reached before this step with
two `GenServer.reply/2` to one caller of another node.

Seen on two real nodes: the reply of an action (3 of 3 runs the
model's one outcome); two reply actions to one call, where every
run looked at (about 30) had the second as a stray message -- the model has that outcome
and the one where it is dropped, which the nodes did not show (argued
from the alias, not seen). In the model only: the reply lost with the
link (nodedown with the state changed), the caller that asks again and
is counted twice, and the caller that waits for the second reply for
ever.

Also: since step 116 every formatted result without `cover:` had a
line `false` (two for an exhaustive check). Fixed, with a test.

A call between nodes on three nodes (step 117 had none): two callers
on two nodes, a server on the third, and a link that goes between one
caller and the server. The model has the four outcomes argued for, in
724 states; not run on real nodes, where it is a race.

The delivery assumption of a scenario with nodes now says what was said
of calls only: `{name, node}` is looked up when a message is sent or a
monitor is made, not when it arrives. A run where the name is
registered while the message is on its way is missing from the model.
On two nodes that needs the message to be overtaken by a later one of
its sender to the same node (allowed, not expected); on three nodes a
relay through the third node is enough. Not fixed: the signals on their
way are addressed to a process, and a name as an address is a change of
its own.

One failure in the full run of this head on OTP 29 (1346 of 1347), none
on OTP 27: step 90's "registered on both sides of a partition" on real
nodes, where the second registration was refused (`{:error, :taken}`)
after the nodes had been disconnected. Alone the file passes. Ruled
out: that the first registration makes the link again (40 of 40 probes
on two nodes had no link up to 400 ms after it). The cause is not
known; the test now prints what the two nodes list when it happens.

## Step 119: a name of another node is looked up when the signal arrives

Until here a message to `{name, node}` of another node, a monitor of
it, and the monitor and the request of a call to it were given to a
process when they were sent (`ResAt`, `ServerAt` in the sender's step).
On the BEAM the other node looks the name up when the signal arrives.
The runs in which a process takes the name, gives it up or ends while
the signal is on its way were missing. They are there now, for `send`,
`GenServer.cast`, `GenServer.call` / `:gen_statem.call` (two look-ups:
the monitor's and the request's) and `Process.monitor`. `{:global,
name}` is as it was.

### The BEAM

The emulator's source is not in the installed OTP and was not read.
What follows is the distribution protocol as it is documented (from
memory, for `MONITOR_P`), as `erl_interface` of OTP 28 has it for
`REG_SEND` (`send_reg.c`: the header is `REG_SEND, from, cookie,
toname`, a name and no pid), and what the nodes showed (below):

- `send({Name, Node}, Msg)` goes out as `REG_SEND` with the name, not a
  pid; the receiving node looks the name up when it handles it, and
  drops the message when nobody has it.
- `monitor(process, {Name, Node})` goes out as `MONITOR_P` with the
  name; the receiving node looks it up, and with nobody answers
  `MONITOR_P_EXIT` with `noproc`. The `DOWN` message names `{Name,
  Node}`.
- `gen:do_call/4` to `{Name, Node}` is that monitor and then that send
  (step 117, `gen.erl`): two look-ups, one after the other.
- What one process sends to one node goes over one connection and is
  handled by that node in the order it was sent. This is argued (one
  ordered stream per pair of nodes) and nothing the nodes showed speaks
  against it; it was not forced.

### The model

`priv/tla/GlaKernel.tla`; no new variable, no new field of `sys`,
nothing new read from the generated module (the hand models are
unchanged).

- **The entry.** A signal to a name is an entry of `sys.doomed` with
  seven elements: `<<carrier, payload, sender, kind, pos, address,
  before>>`, kind `"mail"` or `"monitor"` (`NamedSignal`). The first
  element is not its receiver. It is a process of the node the address
  names (`NameCarrier`: the process that has the name when the signal
  is sent, else a fixed process of the node that is no spare, a spare
  being on a node only once it is started), so that `Disconnect` and
  `NodeDown` find the entry by its node as they find every other, and
  `PosIn`, `Between` and the renumbering work as they are. A node with
  no process of the scenario never has a name: no entry, the message is
  dropped as before. `before` is for the order (below).
- **The arrival** (`ReapNamed`, an action beside `Reap`: no link is
  being made, and everything its sender sent to the node before it has
  arrived).
  The name is looked up in the state of that moment (`ResAt`). A
  message goes into the mailbox of the process that has the name, or
  nowhere. A monitor becomes an entry of `sys.mons` of that process, as
  a monitor of a pid is one; with nobody, the `DOWN` message with
  `noproc` goes on its way back as a `"down"` signal from the carrier
  to the caller (an entry of six elements, the address being the
  sixth, so that it can be told from other `DOWN`s: below).
- **The senders.** `send` and `cast` (`MailNamed`, in `WaitMail` and in
  `Apply`); the kernel's `monitor` (so also `:gen_server.send_request`
  of the prelude); `FarCall`: the monitor, then the request, both named
  and in one line. A monitor of a name does not wait for the caller's
  earlier messages to arrive (a monitor of a pid does, see step 117):
  it is a signal behind them.
- **The link goes, the node stops.** Named mail on its way is lost with
  the other mail (the existing filters; `NodeDown` also takes what is
  carried by a process of the node that was never started). A monitor
  that is on its way, and a `noproc` that is on its way back, become
  `noconnection` (`gla_pend`, `gla_back` in `Disconnect`; `gla_named`,
  `gla_back` in `NodeDown`): the caller's node ends the monitor when
  the connection ends, whatever was on the wire.
- **The monitor is taken away while it is on its way** (`DropMon`):
  `demonitor` (with `:info`: true, the monitor was there),
  `give_up_request`, and `FarUnmon` (a call that times out; a reply
  cannot come before the monitor has arrived, it is behind it).
- **Who watches.** A process that has ended and has such a monitor on
  its way: the entry arrives and does nothing.

### The order, and why a carrier

On the BEAM what one process sends to one node is taken in by that
node in the order it was sent. The kernel does not have that order for
signals to pids: it has the order of one sender's signals to one
receiver, and none between two receivers (the BEAM's documented
promise). For a signal to a name the receiver is not known until it
arrives, and any process of the node may be it. So such a signal keeps
its place among ALL the messages and monitor requests of its sender to
that node: it arrives after those sent before it, and those sent after
it arrive after it (`NotBefore`, in `Reap` and `ReapNamed`). Every
such constraint is one of the connection's, so no run of the BEAM is
lost by them; and two signals by pid to two processes stay unordered as
they were.

How it is kept. In the carrier's line the position says it, as for
every entry. For the sender's other lines to that node the entry has
`before`: pairs `<<receiver, k>>`, "the entries of that line at
positions up to k were sent before this one"; a line that is not
listed has only entries sent after it. `Passed` (what `Reap`,
`ReapNamed` and `DropMon` leave of `sys.doomed`) moves `k` with the
positions and drops a pair that has nothing before it any more; the
entry arrives when `before` is empty. A link that goes and a node that
stops take the entry and the lines it names together.

An earlier version of this step ordered a named signal within its
carrier's line only. That was sound too, and it had a run no node has:
step 99's `asks_twice` sends a message to `{:srv, right}` while nobody
has the name and then `:go` to the new process, which takes the name
on `:go`; with the two unordered the message found the new process
(the test failed with a second outcome, `{:got, {:ping, _}}`). With
the order of the node it is lost, as on the nodes and as before.

Why a carrier at all. A signal on its way has to be lost with a link
and with a node, and it should not make new states where nothing has
changed. A new field of `sys` for signals to names would need a twin
of every place that takes signals away by node. With the carrier,
where the name stays with one process (nearly every program) a message
or a cast to it is the entry the kernel made before, at the same
place: the runs are the old ones (step 117's cast to a name: 76
distinct states before and now). A monitor of a name is a signal now
where it was there at once, and a signal to a name nobody has is on
its way where it was dropped at once: more states (step 117's call by
name 44 to 46 distinct states, its call to a name nobody has 38 to
52).

What the model has in addition (runs one connection does not have):

1. A `noproc` on its way back and a message of a process of that node
   that is not the carrier are not ordered. `asks` on three nodes: the
   monitor finds nobody, the server takes the name, handles the
   request, and its reply is in the caller's mailbox before the
   `DOWN`: the call returns the reply. On the wire the `noproc` is
   first. The result is the one of the run in which the name was taken
   before the monitor arrived, which the BEAM has.
2. A `noconnection` for a monitor that found one server, and the reply
   of another server (the name moved between the two look-ups) that
   comes over a new link, are not ordered.

Both are the kernel's rule for two senders, which a node and one of
its processes are here.

### What is still missing, and why

- **Without `async_signals` a death waits for everything on its way.**
  `Bury` waits for `HardDoom = {}`, and nobody runs while a dead
  process is not buried (`Calm`): the kernel's rule that an exit signal
  takes effect when it is sent (an assumption the result lists). So a
  message that is on its way when a process dies arrives before anyone
  hears of the death. "The server ends and a new one takes the name
  while the request is on its way" is a run with `async_signals: true`
  only (`restarts` in the test: the outcome `{:killed, 101}`, the
  monitor found the first server and the request the second, is there
  with the option and not without). A name that is given up and taken
  again (`Process.unregister/1`, `Process.register/2`) and a name that
  is taken late need no option. This is older than this step and for
  pids too: on three nodes, a message of a to a process of c that is on
  its way while another process of c dies cannot arrive after the
  `DOWN` that a third process of c gets. Not changed.
- **`{:global, name}`**: out of scope, as it was.
- **`node_steps: :together`** falls back (below).

### Seen on real nodes

`test/step119_late_lookup_test.exs`, fixture
`test/fixtures/late_lookup.ex`; the same functions in the model and on
`:peer` nodes. In the test each program runs three times on the nodes;
the counts here are from runs outside the test (`TwoNodes.run`,
`ThreeNodes.run`; OTP 28, one machine, partly while a check was
running).

Three nodes, the programs whose result differs from the kernel before
this step. alice (a) sends to the name on c, then tells bob (b), who
tells carol (c), who takes the name: the name is taken because of
something alice did after she had sent. Looked up at the send, nobody
has it. "Line": a and c have no link at the start (`links: [{:a, :b},
{:b, :c}]`), so the signal waits for the link to be made while the
relay goes over links that are there.

| program | kernel before | model now | nodes, every link | nodes, line |
|---|---|---|---|---|
| `sends`: two messages to `{:box, c}` | none arrives | none; the second; both in order | 30 of 30 none | 50: 12 none, 38 both |
| `casts`: `GenServer.cast({:counter, c}, :inc)` | 0 | 0; 1 | 30 of 30: 0 | 50: 48 times 0, 2 times 1 |
| `watches`: `Process.monitor({:box, c})` | `noproc` | `noproc`; `normal` (the box ends later) | 30 of 30 `noproc` | 50: 13 `noproc`, 37 `normal` |
| `asks`: `GenServer.call({:counter, c}, :inc)`, alice tells bob first | reply/1; `noproc`/0 | these, and `noproc`/1 | 30: 25 `noproc`/0, 5 reply | 50: 49 reply, 1 `noproc`/0 |

So "taken while the signal is on its way" was seen for a message (38
runs), a cast (2) and a monitor (37), each an outcome the kernel before
did not have. For the call the nodes showed the two outcomes both
kernels have. Not seen: "the second message only" and `noproc` with
the request handled (both need the name to be taken between two
signals that follow each other on one connection).

Two nodes:

| program | model | real nodes |
|---|---|---|
| name there first, two messages; nobody has the name; a monitor of a name and `:stop` to it; a monitor of a name nobody has; `demonitor(ref, [:info])` at once | one outcome each (`[1, 2]`; `[]`; `normal`; `noproc`; `{true, :nothing}`) | 3 of 3 each (in the test) |
| a monitor of a name, then `Node.disconnect/1` | `noconnection` | 23 of 23 |
| the same of a name nobody has | `noproc`; `noconnection` | 23 of 23 `noconnection` |
| a monitor of a name, then the node stops | `noconnection` | 23 of 23 |
| `sends_now`: sent and taken at any moment | none; the second; both | 23: 12 none, 11 both |
| `moves`: the name goes from one server to the other during a call with a time | reply of the first; reply of the second; `noproc` (nothing counted, or the second has counted); `timeout` | 23 of 23 the reply of the second |
| `restarts`: the server is killed and a new one takes the name | reply of the first, of the second; `killed`; `noproc` with and without the count; with `async_signals` also `killed` and counted | 23 of 23 the reply of the second |

`noconnection` for a monitor of a name nobody has is an outcome the
kernel before did not have (it had `noproc` only) and the only one the
nodes showed.

### Argued only

- That the order constraints are the connection's (above): not read in
  the emulator's source and not forced on real nodes. What supports
  it: step 99's `asks_twice` (a message to a name nobody has, then
  `:go` to the process that takes the name on it) has the message lost
  on real nodes every time, in that test since step 99.
- `noproc` with the request handled (`asks`, `moves`, `restarts`); the
  second message only; `timeout` for a monitor that found the first
  server and a request that found nobody; `killed` and counted. None
  was seen: each needs something to happen on the server's node
  between two signals that arrive one after the other.
- The two kinds of additional runs (above) were not looked for on
  real nodes; they are argued not to be there.
- `async_signals` has no counterpart to switch on; its checks are model
  only (the nodes' outcomes are among them).

### `node_steps: :together`

`GlaNodeStepsOk` has one more conjunct: every entry of `sys.doomed`
has five elements (no signal to a name, and no `noproc` of one on its
way back). A run that makes a named signal fails it, and the
check is done again with the steps apart (the test compares the two:
same verdict, same ends, same number of distinct states). No new rule
for steps that go first.

This costs: a program that sends to `{name, node}` gains nothing from
the option any more. Group's shards send to `{shard, node}`, so its
scenarios, where step 110 measured 14 to 51 % of the states, fall back
now. Sketch of why the fallback may not be needed (not checked, not
used): `ReapNamed` reads, of the node it arrives at, the names and who
is alive, and writes a mailbox, `sys.mons` and `sys.doomed`; names and
lives change only in the end of a step that is a call of the kernel
(`register`, `unregister`, a start, an exit), none of which is in
`GlaLocalOps` or inside a step taken together; the rest is what the
argument already says of a message that arrives. The sender's step
reads the other node's names for the carrier, as it read them before
for the receiver.

### Controls

The kernel of before (`GLA_PRIV`, the files of `59e8125`) and this one,
the same tests, `GLA_STATES` compared line by line.

25 test files, as `mix test` runs them (no `:slow`): steps 83, 88, 89,
90, 91, 92, 94 (both), 96, 97, 98, 99, 101, 102, 103 (node identity),
104, 105, 107, 108, 109, 110, 111, 116, 117. Every test passes with
both kernels. 288 checks; 223 lines are the same (name, kind,
generated, distinct). The 65 others, all with the same kind:

- 10 are the fuzz modules of steps 94 and 103, whose names are drawn
  anew each run; their counts are the same.
- 4 are step 92's (Highlander: `kill_named`, `part_named`, `part_two`,
  `solo_kill_two`). They have no signal to a name of another node. They
  run with 4 TLC workers and their counts are not the same from run to
  run: `solo_kill_two` with the kernel of before, twice: 523/191 and
  518/192. Nothing can be said from them; the 8 other checks of the
  file are the same.
- 6 are step 117's with a name of the other node (`name`, `noproc`,
  `door`, `gate`, `async_noproc`: more states, the monitor is a signal
  now; `cast`: 76 distinct both, 216 and 200 generated).
- 8 are step 99's; each has a `send` to or a monitor of `{:srv, node}`
  (`ask/1`, `watch/1`, `request/1`, `asks_once/2`). Same kinds, same
  outcomes (the tests pass unchanged), up to 30 more distinct states.
- 37 are Group's (steps 94, 97, 98, 101, 102, 104, 109, 111): Group
  sends to `{shard, node}`. Distinct states: the same in 3, 6 to 392
  more in the others (of 1061 to 68984). Generated states: fewer, by up
  to two fifths. Why fewer was not looked into to the end; what is known:
  a message to a name keeps the place among its sender's messages to
  the node, where before two receivers of a node had no order.

So every check without a signal to a name of another node that can be
compared has the counts of before (the 4 of Highlander cannot be
compared).

No expectation of a test that was there before this step is changed.

On one node nothing of the change is reached: `FarName` is false
without nodes, every entry has five elements, `ReapNamed` asks for
seven, and `Passed` and `NotBefore` do nothing without an entry of
seven.

### Found on the way

- **A monitor of a process of another node that is gone, and the link
  goes**: the kernel has `noproc` only (`LateDown`; `Disconnect` leaves
  such a monitor alone, `NodeDown` does not). Real nodes: `Process.
  monitor(pid)` of a dead process of the other node and then
  `Node.disconnect/1`, 20 of 20 `noconnection` (`watches_dead_cut`).
  Not changed in this step: it is not about names, and it changes the
  runs of scenarios with pids only. A change that was written and not
  tried: in `Disconnect`, the monitors of `sys.mons` with `of = NoProc`
  whose address is across the link become `DOWN` with `noconnection`
  and are taken away.
- Without `async_signals`, what is on its way arrives before a death is
  told (above). The delivery assumption says so now.

## Step 121: laws ready to use: an agreed owner, at most once, an answer that agrees

Three laws more in `GlaPlus.Laws` (functions of the view in
`GlaPlus.Laws.Distributed`, as the others), and one predicate for
`cover:`. `priv/tla/GlaKernel.tla` is not touched. Tests:
`test/step121_laws_test.exs`, fixtures `test/fixtures/laws121.ex` with
step 107's registries and step 117's counter.

### `agreed_owner(holder, among, instances, when: ..., key: ...)`

States: let S be the instances whose node is not in `view.down`. If
the mode is `:linked` and two nodes of S have no link, true. Otherwise
(and always with `when: :always`): S is empty, or all of

- `holder(view, instance)` (with `key:`, `holder(view, instance, key)`),
  taken as a pid (a name of a process of the scenario is replaced by
  its pid), is the same for every instance of S;
- that pid is alive: a process of the scenario whose `view.alive` is
  true, or a process started during the run that has not ended;
- with `among` a list of names: it is the pid of one of them (`:any`:
  no such condition).

Does not state: which of `among` owns; that the owner knows it; that
there was an owner at any earlier moment. All instances naming nobody
(`nil`) is false, so as an invariant it fails before the first
registration: it is meant for `finally:`. With no instance up it is
true, where `exactly_one/3` is false (it counts 0); both are kept as
they are and the docs say so for the new one.

Tests (two registries `Fix.DistLaws.Names`, `:careful`, one on each
node; all exhaustive, default bounds):

| scenario | law | result | distinct states |
|---|---|---|---|
| one client registers, in `keep_alive` | `ends_linked` + `agreed_owner` among `[:ca]` | pass | 23 |
| the same | `agreed_owner` among `[:na]` (the owner is not one of them) | counterexample | 23 |
| the client is not kept alive | `converges` of the owner, `exactly_one` asked of each registry | pass | 23 |
| the same | `agreed_owner` | counterexample (both name the client, which has ended) | 23 |
| a client on each node registers the same key | `exactly_one` asked of each registry | pass | 164 |
| the same | `agreed_owner` | counterexample (each registry names its own client; both live) | 164 |
| the same | `converges` of the owner | counterexample | 164 |

So the dead owner is missed by `converges` and by `exactly_one`, and
the two owners are missed by `exactly_one` asked of each registry
(`converges` finds them). "exactly_one misses it" depends on how it is
asked: with the predicate "some registry names this client" over the
two clients it counts two and fails. The test uses the form that
passes and says so.

### `at_most_once(effects, requests)`

States: `size(effects(view)) <= asked`, where the size of a number is
the number and of a list its length (repetitions count), and `asked`
is `requests` if it is a number, else `requests(view)` as a number or
as the count of the different elements of a list. Anything else raises
(the check is `:unsupported`), as a predicate that returns no boolean
does since step 113.

Does not state: that an effect is there (zero passes); which request
an effect is of (two of one and none of another are "two of two");
anything about retries by itself. It finds the caller that asks again
only in a scenario that has such a caller and loses a reply.

Tests:

| scenario | by hand | the law | distinct |
|---|---|---|---|
| `examples/retry/retry.exs` (asks again, no id) | counterexample | counterexample, the same trace line for line | 180 |
| `examples/retry/retry_with_id.exs` | pass | pass | 207 |
| `Fix.RemoteCall.insists` + `cuts` | (step 117: counterexample) | counterexample | 180 |
| the same, requests from the view (`[:r1, :r1]`: one) | | counterexample | 180 |
| `Fix.RemoteCall.asks_once` + `cuts` | (step 117: pass) | pass | 139 |
| one node, a call with a time that is asked again after the timeout | | counterexample | 13 |
| the same, not asked again | | pass | 12 |

`Example.LedgerLaws.entries/1` is new in `examples/retry/ledger.ex`
(at the end: the lines of the guide's trace are the same); the
scenario files keep the invariant written by hand.

### `answered_agrees(outcome, agrees, callers)` and `covers_unanswered(outcome, agrees, callers, answer)`

States: for every caller of `callers` with `outcome(view, caller) ==
{:answered, answer}`: `agrees(view, caller, answer)` is `true`. For a
caller that is `:unknown` or `:pending` nothing is asked. Another
outcome, or an `agrees` that returns no boolean, raises.
`covers_unanswered`: some caller is `:unknown` and `agrees(view,
caller, answer)` is true.

Does not state: what the caller believes. It sees the caller's result
through the user's `outcome`; "a caller that got nodedown knows
nothing" is in the law as "nothing is asked of `:unknown`", and it is
the user's function that has to return `{:answered, conclusion}` for a
caller that concluded something from a nodedown. Nor that any caller
is answered, nor that an `:unknown` happens (that is the cover's). As
an invariant it is asked in every later state too, so `agrees` has to
be written to stay true (`>=` for a counter).

Tests (a counter on the right node, a caller and a process that takes
the link away on the left):

| caller | entries | result | distinct |
|---|---|---|---|
| returns the nodedown as it is (`asks_once`) | the law in `finally:` and `invariants:`; `cover:` an `:unknown` with the counter at 1 or more, and one with it at 0 | pass, both covered | 139 |
| takes nodedown for "not counted" (`Fix.Laws121.denies`) | `finally:` | counterexample: the counter handled `:inc`, the link went, the caller returned `:not_counted` | 107 |
| asks again (`insists`) | `finally:` | pass (what it was answered is true; the second count is `at_most_once`'s to find) | 219 |
| `asks_once`, an `outcome` that returns the result as it is | `finally:` | `:unsupported`, `not_an_outcome` | 69 |

Not tried in the model: `answered_agrees` with a timeout instead of a
nodedown (the function does not tell them apart; only `at_most_once`
has a timeout scenario), more than one caller (on hand-written views
only), and `agreed_owner` with `when: :always` or across a partition
or a stopped node (hand-written views only).

### Names

`GlaPlus.Scenario.new/1` now refuses an entry `{GlaPlus.Laws.Distributed,
fun, args}` whose `fun` is not a law (the message lists the laws;
`cut_and_heal`, the process of `partition_heals/3`, is none) or whose
number of arguments is not the law's, in `invariants:`, `finally:`,
`cover:`, `cover_finally:` and `observe:`. For `agreed_owner` the
nodes and instances are checked as step 113 does and each name of
`among` is a process of the scenario; for `answered_agrees` and
`covers_unanswered` each caller is. An unknown option of a law was an
error already; the message now lists the options the law takes, and
options that are no keyword list are an `ArgumentError` (before: a
`FunctionClauseError` from `Keyword`).

A typo in `among` or in the callers would make `agreed_owner` fail,
not pass; a typo in the callers of `answered_agrees` would make it
pass (no result: `:pending`), which is the case step 113 is about.

The functions are also called directly on views written in the test
(no TLC), case by case for the three laws and the cover: among them the
modes, a node that is down, a process started during the run, and the
errors.

### Step 90's registration refused under a partition: the cause

The failure of step 90's "registered on both sides of a partition" on
a loaded machine (the right node's `register` answered `{:error,
:taken}` after `Node.disconnect/1`) was the kernel's `:global`, not
Group.

At `nodeup` the `global_name_server` of each node begins a handshake
with the other (`init_connect`, then its locker process sets a lock on
both nodes, the names are exchanged, the lock is deleted). The locker
sets and deletes its lock with `gen_server:multi_call/3`, whose
monitor of `{global_name_server, Node}` makes a connection when there
is none. The test parted the nodes right after `Node.connect/1`
returned; when the link went while that handshake was not over, the
locker's next call made the link again, within milliseconds of the
`nodedown`. Group then did what it does at `nodeup` and sent the left
registration to the right node.

Seen, in a loop of the test's steps on two `:peer` nodes with every
send to another node and what `net_kernel` is told traced on both
(scripts not kept):

  * under load (8 to 24 busy processes beside it), 6 of 130 runs had
    the link again (one more in a first batch whose number of runs was
    not counted), 4 of them with `{:error, :taken}` on the right; in
    the other two both registrations were answered `:ok`. Without
    load, 2 of 450.
  * in each run of the last batch that had it (4 runs, one of them on
    both nodes), `net_kernel` was sent `auto_connect` directly after a
    send of `{:"$gen_call", _, {:set_lock, _}}` or `{:del_lock, _}` to
    `{:global_name_server, other}` by the process whose current
    function is `global:loop_the_locker/1`, itself directly after the
    `nodedown`; the `nodeup` followed within 10 ms. Between the
    `nodedown` and the `nodeup` those runs had 5 calls of the locker,
    4 other sends of `:global` and none of Group (whose sends are all
    `:noconnect`; `Group.PeerReconnect` was not involved).
  * `Node.list/0` on the right node can be `[]` in between, which is
    how the test went on to its registrations.

Waiting for `:global.sync/0` on both nodes before the test begins had
no link again in 104 runs under load, but it does not close the gap:
the locker deletes its lock after the name server has told the callers
of `sync/0` (global.erl, `cancel_resolved_locker`), and a `nodedown`
has it cancelled, which can end in the same calls. So the peers of step 90 and of
step 94 (the same steps, 300 ms after the link) are now started with
`-kernel dist_auto_connect never`: a link is made by `Node.connect/1`
only, and parted nodes stay parted until the test connects them. With
it: no link again in 104 runs under load and 950 without. In none of
those was a call of the locker after the `nodedown` seen, so the
refusal itself was checked apart: after `Node.disconnect/1`, a
`gen_server:multi_call([other], :global_name_server, {:del_lock, _})`
linked the nodes again in 20 of 20 runs with the default and in 0 of
20 with `never`.

For a user of Group (or of anything else that is to be tested under a
partition made with `Node.disconnect/1`): on nodes with the default
`dist_auto_connect` a partition made less than about a second after
the nodes were connected may not last. That is OTP's, and nothing to
report against Group.

Not the same: step 101's `parted` and `joins_before_shard` under load.
Their nodes come from `GlaPlus.TwoNodes`, which waits for
`:global.sync/0` on both, and their first partition or stop is 1000 ms
later; the failure of `parted` was a read at 500 ms, before its
partition, that did not have the other node's join yet. Their cause
was not looked for again here and they are unchanged.

(While looping: `:peer.start/1` now and then did not return for a
minute under load. Not looked into.)

### Reading a long trace

`GlaPlus.TLC.Output.parse/1` took most of its time for a long
counterexample in `GlaPlus.TLC.Value.parse/1`, and there in the tokens:
a `Regex.scan/3` over the text of every variable of every state, then
`List.flatten/1` of its matches. A trace of 26.6 MB (359 states of
three nodes) has 5026 values and 3.9 million tokens: 7.1 s for the
scan and 0.7 s for the flatten out of 10.7 s for the values and 19.5 s
for the whole, on the loaded machine. Of the rest: the two regular
expressions that cut the output into states and variables 0.5 s, the
outcome and the statistics 0.7 s; what is left of it was not
attributed. Turning the steps into the lines of `r.trace` afterwards
is not where the time goes (0.2 s for every `in` and `out` of the
largest trace below, in full). Most of the text is the spaces TLC
indents with.

The tokens are now read byte by byte (binary matching, eight spaces at
a time), and a string without a backslash is not copied character by
character. What is read is the same, also for text that is no value
(the regular expression passed over what matched no token; so does
this, a quote that opens no string and a backslash before a line end
included).

Times of `Output.parse/1` on saved outputs of TLC (`MC.out` of earlier
runs, read again; other runs were going on beside, twice each, the
second in brackets):

    output                              size     states  before          after
    group_node_restart_again_mutant     22.4 MB  372     7.4 s (7.6)     1.9 s (1.5)
    group_three_line_link_goes_mutant   26.6 MB  359     4.4 s (5.4)     2.0 s (1.9)
    group_three_withdrawn_law           21.2 MB  287     7.1 s (6.8)     1.5 s (1.4)
    tracker_lossy_update                21.2 MB  141     3.4 s (3.5)     0.9 s (0.7)
    shard_t1                            63.7 MB  458     13.0 s (13.6)   3.5 s (3.6)

With 12 to 24 busy processes beside it the first four took 15.6, 18.7,
15.3 and 6.9 s before (which puts the largest near the 47 s that were
seen) and 2.8, 3.8, 2.2 and 2.3 s after, under a lighter load.

That the result is the same: the parsed output of the old code (the
outcome, the trace, the terminals and the statistics) was written to
a file with `term_to_binary/1` and compared with `===` to that of the
new code for 13 saved outputs: the five above (Group on two and on
three nodes, two of Phoenix.Tracker), the same restart found by a
random search, a witness of a call between two nodes
(`remote_call_race_server_side`), a mutant of Group's journal (one
process), `fuzz_M75138`, `dec_review_typoright`,
`dist_laws_heals_union`, `lock_law_apart`, and one with terminals and
no trace (`group_mutant_authority/outcomes.out`). All the same. And 300 000 random texts made of tokens, parts of
tokens, quotes, backslashes, line ends, bytes that are no UTF-8 and
combining characters had the same tokens from the regular expression
and from the new code, and every string among them was read the same.
`test/trace_reading_test.exs` (no TLC) has what a value and a trace
are read as; it passes on the old code too.

What is left is spread: the bytes of the indentation, the two regular
expressions, and building the values.

Tests after the change: `test/trace_reading_test.exs`,
the files of steps 0, 1, 2, 4, 16 and 117 (81 tests), and the tests
on real nodes of steps 90 and 94 (10; the slow ones of step 94 not).

## Step 120: a monitor of a pid of another node whose process is gone

Step 119 found it and left it: `Process.monitor(pid)` of a process of
the other node that has ended, then `Node.disconnect/1`, gave
`noconnection` on real nodes every time, and the kernel had `noproc`
only. The monitor was an entry of `sys.mons` with nobody behind it
(`of = NoProc`), `LateDown` said `noproc` some time later, and
`Disconnect` left it alone (`NodeDown` did not).

### The BEAM

As in step 119, the emulator's source was not read. What is documented
of the protocol (from memory): `monitor(process, Pid)` of a pid of
another node goes out as `MONITOR_P`; the other node answers
`MONITOR_P_EXIT` with `noproc` when the process is gone. Until the
answer is in, the monitor is one of the caller's node like any other
monitor of a remote process, and the connection that ends ends it with
`noconnection`. What the nodes showed is below.

### The model

`priv/tla/GlaKernel.tla`; no new variable, no new field of `sys`,
nothing new read from the generated module (the hand models are
unchanged).

- **The request is a signal** (`FarGone`: a pid of another node whose
  process is not alive; in the kernel's `monitor`, so also in
  `FarCall`, the monitor of `GenServer.call`, and in
  `:gen_server.send_request`). It is step 119's entry of seven
  elements, kind `"monitor"`, with the pid as its address and the
  process the pid names as its carrier (`NameCarrier`; that process is
  of the node the request goes to, and it stays gone). Nothing is put
  into `sys.mons`.
- **It arrives** with `ReapNamed`, unchanged: nobody is found, and the
  `DOWN` message with `noproc` goes on its way back as the entry of six
  elements.
- **The link goes, the node stops**: `Disconnect` and `NodeDown` turn
  the request that is on its way (`gla_pend`, `gla_named`) and the
  answer that is on its way back (`gla_back`) into `noconnection`, as
  they did for a name. No line of them is changed for this.
- **The order**: the request has its place among everything its sender
  sent to that node (`before`, `NotBefore`), as a monitor of a name
  has. The step that makes it does not wait for the sender's earlier
  messages to that process to arrive any more (it did: a monitor of a
  pid is otherwise there at once, so it had to); it is a signal behind
  them.
- **`demonitor`, a call that times out, `give_up_request`**: `DropMon`
  takes the request away while it is on its way (`demonitor(ref,
  [:info])` is true). While the answer is on its way back these steps
  wait for it to arrive, as they wait for every `DOWN` that is on its
  way (the kernel's rule since before this step). On the BEAM a
  monitor can be taken away in that window too, and no `DOWN` comes
  then; for the caller that run is the one in which the monitor was
  taken away before the request arrived (true, no `DOWN`), and nobody
  else can tell when a request that finds nobody arrives. Argued.
- **Nothing else is left in `sys.mons` with nobody behind it and an
  address on another node**: every node of a scenario has a process
  (`GlaPlus.Scenario`), so a name of another node always has a carrier,
  and a pid is its own. The change sketched in step 119 (`Disconnect`
  ends such entries of `sys.mons`) is therefore not made: there is no
  such entry.

A monitor of a process of the caller's own node that is gone is as it
was (`sys.mons`, `LateDown`).

So both outcomes are runs: `noproc` when the request and its answer
have arrived before the link goes, `noconnection` otherwise; without
`async_signals` and with it.

### What is more than the BEAM has, and what is less

More (runs no connection has; nothing is lost by them):

1. The answer on its way back has no place among the messages of the
   processes of that node (step 119's first additional run, here for a
   pid). `watches_dead_asks_cut`: monitor, then a ping to bob and his
   pong, then `Node.disconnect/1`. On one connection the node's
   `noproc` is ahead of bob's pong; the model also has the run in
   which the pong is first and the link goes: `noconnection`. The nodes
   showed `noproc` 20 of 20.

Less (as before this step, and listed in the result's assumptions):

2. Without `async_signals` a death waits for everything that is on its
   way (`Bury`, `HardDoom = {}`): the request and its answer arrive
   before any death is told. With `async_signals` not.
3. `node_steps: :together`: a scenario with such a monitor falls back
   to steps apart (`GlaNodeStepsOk`: every entry has five elements).
   The test compares the two.

### Seen on real nodes

`test/step120_dead_monitor_test.exs`, fixture
`test/fixtures/late_lookup.ex` (its "step 120" functions and step
119's `watches_dead_cut`, `sends_dead`); the same functions in the
model and on two `:peer` nodes (`GlaPlus.TwoNodes`). bob starts a
process, waits for its `DOWN` and sends alice the pid. In the test each
program runs three times on the nodes; the counts are from 20 runs each
outside the test (OTP 28, one machine).

| program | kernel before | model now (the same with `async_signals` where checked) | real nodes |
|---|---|---|---|
| `watches_dead_cut`: monitor, `Node.disconnect/1` | `noproc` | `noproc`; `noconnection` | 20 of 20 `noconnection` |
| `watches_dead`: monitor | `noproc` | `noproc` | 20 of 20 `noproc` |
| `watches_dead_asks_cut`: monitor, ping and pong, `Node.disconnect/1` | `noproc` | `noproc`; `noconnection` | 20 of 20 `noproc` |
| `unwatches_dead`: monitor, `demonitor(ref, [:flush])`, ping and pong, a `DOWN` in the mailbox? | none | none | 20 of 20 none |
| `watches_dead_halt`: monitor, the node stops | `noproc`; `noconnection` | the same | 20 of 20 `noproc` |
| `asks_dead` / `sends_dead_waits`: `GenServer.call(pid, :inc)` | `noproc` | `noproc` | 20 of 20 `noproc` |
| `asks_dead` / `sends_dead_cuts`: the call, and bob takes the link away | `noproc` | `noproc`; `{:nodedown, node}` | 20 of 20 `noproc` |

So on real nodes both outcomes of a monitor and a link that goes were
seen: `noconnection` when the link goes right after the monitor,
`noproc` when a round trip is in between. The kernel before had the
second only, for both programs.

### Argued only

- `{:nodedown, node}` for a call to a pid whose process is gone: not
  seen (bob's `Node.disconnect/1` never came before the answer). It is
  what `gen` makes of `noconnection`, which was seen for the monitor.
- `noconnection` when the node stops (`watches_dead_halt`): not seen,
  the stop is slow. Both kernels have it.
- `noconnection` in `watches_dead_asks_cut` is a run the BEAM is argued
  not to have (above, 1).
- The window of `demonitor` (above).
- `async_signals` has no counterpart to switch on; those checks are
  model only.

### Controls

The kernel of before (`GLA_PRIV`, the files of `2f0fb9b`) and this one,
the same test files one after the other, `GLA_STATES` compared line by
line. (The comparison was made before the last edits of the kernel,
which change comments and the word of one trace line, `named_gone`; the
test files named at the end were run again after them.)

28 test files as `mix test` runs them (no `:slow`). With nodes, 25:
steps 83, 88, 89, 90, 91, 92, 94 (both), 96, 97, 98, 99, 101, 102, 103
(node identity), 104, 105, 107, 108, 109, 110, 111, 116, 117, 119. On
one node, 3: steps 16 (receive), 36 (spawn, with monitors of processes
that are gone) and 95.

Every test passes with the kernel of before. With this one every test
passes but one of step 110 (below). 348 checks with each kernel; 323
lines are the same (name, kind, generated, distinct). The 25 others,
all with the same kind:

- 16 are fuzz modules of steps 94, 95 and 103, whose names are drawn
  anew each run; their counts are the same.
- 4 are step 92's (Highlander: `kill_named`, `part_named`, `part_two`,
  `solo_kill_two`), the four whose counts are not the same from run to
  run (step 119, 4 TLC workers). They cannot be compared. Highlander
  does monitor a pid that can be of the other node and gone
  (`highlander.ex:78`), so a difference is to be expected there too;
  which part of these four it is was not looked into. The 8 other
  checks of the file are the same.
- 2 are step 117's `noproc` and `async_noproc`: `asks_nobody` ends
  with a call to the pid of a server that has ended (48 to 50 and 52
  to 54 distinct states). Same outcomes.
- 1 is step 99's `node_restart_server`: a monitor of a pid of the node
  as it was before it stopped (140 to 148 distinct). Same outcome
  (`noproc`).
- 2 are step 110's `linked_apart` and `linked_together` (136 to 152
  distinct): carol monitors bob, of another node, who may have ended.

The 33 checks of the three files on one node are the same (step 95's
six under new names). On one node nothing of the change is reached:
`FarGone` is false without nodes. A monitor of a process of the
caller's own node is not `FarGone` either.

### An expectation that is changed

`test/step110_node_steps_test.exs`, "a receive that does not wait,
after a read that a process of its node changed since": it asserted
that the scenario is checked with the steps together. Carol's monitor
of bob (another node) can find him gone; that is a signal with seven
elements now, `GlaNodeStepsOk` fails, and the check is done with the
steps apart. The test now asserts that (the reason, and the same
number of distinct states as apart). Its ends of runs are asserted as
before and are the same. So that the case the test is there for (the
end "the link and the message" with the steps together) is still
checked together, it has a second scenario in which carol's monitor is
made while bob is there (`links_and_ends_watched`,
`relays_end_watching`): together, the four ends.

No other expectation of a test that was there is changed.

### Found on the way, not changed

- **The `DOWN` of a death that is on its way when the link goes.** A
  monitor of a living process of another node; the process ends, the
  other side waits for its own `DOWN` and takes the link away. On the
  BEAM the monitor is the caller's until the `DOWN` is in, so
  `noconnection` should be possible. The model has `normal` only
  without `async_signals` (a death and its `DOWN` on another node are
  one moment, an assumption the guide names), and `normal` and `noproc`
  with it (`Disconnect` leaves a `DOWN` of five elements that is on its
  way alone). Real nodes: 30 of 30 `normal` (a program outside the
  repository). So `noconnection` there is argued and was not seen;
  nothing was changed.
- Step 119's sketch for `Disconnect` is not needed (above).

## Step 122: the `DOWN` of a death that is on its way when the link goes

Step 120 found it and left it: a process monitors a living process of
another node, that process ends, and the link between the two nodes
goes before its `DOWN` has arrived. The kernel had `normal` (the reason
of the death) and never `noconnection`; step 120's program showed
`normal` 30 of 30 on real nodes, so the missing outcome was argued.
Here the emulator's source was read, the outcome was seen on real
nodes, and the kernel has it with `async_signals`. Without the option
nothing is changed and the outcome is still missing (below).

### The BEAM

Read: the emulator's source of OTP 28.5.0.1 (the installed one; a
local checkout of erlang/otp at the tag `OTP-28.5.0.1`), files under
`erts/emulator/beam/`.

- **The watched side.** A process that ends sends `MONITOR_P_EXIT` for
  each monitor of another node only while the connection the monitor
  came over is there (`erl_process.c:13552`
  `erts_proc_exit_handle_dist_monitor`: nothing is sent for
  `ERTS_DSIG_PREP_NOT_CONNECTED`, line 13596, or for another
  connection, line 13600; else `erts_dsig_send_m_exit`, line 13610,
  `dist.c:1496`). What is sent is put into the connection's queue of
  output.
- **The connection ends** (`dist.c:920` `erts_do_net_exits`): the
  output that was not written yet is thrown away (`dist.c:1080`
  `clear_de_out_queues`), and the links and monitors of the connection
  are gone through (`dist.c:1093`, `con_monitor_link_seq_cleanup`,
  `dist.c:370`).
- **The watcher's side.** For every monitor that the connection still
  has, the watcher is sent a `DOWN` with `noconnection` (`dist.c:302`
  `monitor_connection_down`, line 318). A `MONITOR_P_EXIT` that comes
  in over the connection (`dist.c:2687`) is a signal to the watcher,
  and only when the watcher handles it is the monitor looked up, taken
  away and the `DOWN` message made (`erl_proc_sig_queue.c:6379`); a
  second signal for a monitor that is gone makes no message
  (`erl_proc_sig_queue.c:6365`, `6379`). So the monitor is the
  watcher's node's until the watcher has handled the real `DOWN`, and
  a connection that ends before the `MONITOR_P_EXIT` is read ends it
  with `noconnection`. One `DOWN` in every case.
- **A link is the same**: `EXIT` is sent by the process that ends only
  while the connection is there (`erl_process.c:13982`, lines 14020,
  14024, 14031); the connection that ends sends `noconnection` to the
  other end of every link it still has (`dist.c:339`
  `link_connection_down`, `erl_proc_sig_queue.c:2553`), and an exit
  signal of a link that is gone is dropped
  (`erl_proc_sig_queue.c:4677`).

Nothing in it flushes the queue before the connection ends
(`erlang:disconnect_node/1` asks `net_kernel`, which ends the
connection's controller: `net_kernel.erl:1185`, `2124`). So the
outcome can happen: the source says so, and the nodes showed it.

### Seen on real nodes

`test/step122_down_in_transit_test.exs`, fixture
`test/fixtures/down_in_transit.ex`; the same functions in the model and
on two `:peer` nodes (`GlaPlus.TwoNodes`; OTP 28.5.0.1, one machine).
bob (right) starts a worker and monitors it; alice (left) monitors the
worker (or links to it) and sends it `:watching`, which the worker
passes on to bob, so bob knows the worker is watched. bob tells the
worker to end, waits for his own `DOWN` of it, and takes the link away
(`Node.disconnect/1`). alice returns the reason she is told. In the
test each program runs three times on the nodes; the counts are from
30 runs each outside the test.

To see the outcome, the `DOWN` has to be in bob's node's queue still
when the link goes. `backlog_cuts`: before the worker is told to end,
bob sends alice 64 MB with `:erlang.send(alice, msg, [:nosuspend])`
(he goes on while his node writes it out). What was tried first and
showed `normal` only: no large message (step 120's program, and
`ends_cuts` here); the large message sent by the worker itself (a
plain `send` of a process holds the process until there is room, so
the worker ends when it is written out: 5 of 5 `normal`); a third
process that sends it (6 of 6 `normal`, it came too late).

| program | what alice is told, 30 runs |
|---|---|
| `watches` / `backlog_cuts`: a monitor, the large message ahead, the link goes | 30 `noconnection` |
| `watches` / `ends_cuts`: a monitor, the link goes | 30 `normal` |
| `watches` / `ends`: a monitor, no link goes | 30 `normal` |
| `watches_tells` / `ends_cuts_late`: the link goes when alice has the `DOWN` | 30 `normal` |
| `links` / `backlog_cuts`: a link (alice traps exits), the large message ahead, the link goes | 29 `noconnection`, 1 `normal` |
| `links` / `ends_cuts`: a link, the link goes | 30 `normal` |
| `links` / `ends`: a link, no link goes | 30 `normal` |
| `asks` / `serves_cuts`: `GenServer.call` to a server that sends the caller the large message and ends without a reply; the link goes | 28 `nodedown`, 2 `normal` |

So `noconnection` for a death that came before the cut (bob had the
`DOWN` of it) was seen, for a monitor and for a link.

In the model the large message is one byte (`backlog/0` asks for the
node's name: the model's nodes are `left` and `right`); its size makes
no difference there.

### The model

`priv/tla/GlaKernel.tla`, `Disconnect` only; no new variable, no new
field of `sys`, nothing new read from the generated module (the hand
models are unchanged).

With `async_signals` a death makes its `DOWN` messages entries of
`sys.doomed` with five elements, kind `"down"`, from the process that
ended to the watcher (`Bury`), and takes the monitor out of
`sys.mons`. `Disconnect` left such an entry alone: it arrived after
the link was gone, with the reason of the death. Now `Disconnect`
gives every entry of five elements and kind `"down"` that is on its
way over the link that goes (`gla_late`) the reason `noconnection`
(`gla_cut`: the same reference and the same object, the entry keeps
its place). That is step 119/120's way for the answer of six elements
(`gla_back`), for the entry `Bury` makes. A `DOWN` that has arrived
(`Reap`) is in the watcher's mailbox with the reason of the death, and
stays.

Other entries of that shape that are over the link: the `noconnection`
that an earlier `Disconnect` or `NodeDown` made (it stays what it is),
and the `noproc` of `Bury` for a monitor request that had not arrived
when the process ended (it becomes `noconnection`, as on the BEAM: the
watcher's node has the monitor until the answer is in).

So with `async_signals`: `normal` when the `DOWN` has arrived before
the link goes, `noconnection` otherwise. A call to a server of another
node whose `DOWN` is turned so exits with `{:nodedown, node}`
(the caller's rule for a `DOWN` with `noconnection`, step 117).

**`NodeDown` is not changed.** The same holds on the BEAM for a node
that stops. But a node that stops with `async_signals` is refused
("a node that stops, with async_signals, is not modelled"), and
without the option no `DOWN` of a death is on its way (below): the
only entries of that shape `NodeDown` can meet are `noconnection`
already. A change there could not be reached by any check.

### What is still missing, and why

1. **Without `async_signals` the outcome is not there**, as before:
   `Bury` puts the `DOWN` into the watcher's mailbox in the step of
   the death, also on another node, and nobody runs between a death
   and its burial (`Calm`). So bob's `Node.disconnect/1` always comes
   after alice has the `DOWN`: `normal` only, where the nodes showed
   `noconnection` 30 of 30 with the large message ahead. This is the
   kernel's rule "exit signals take effect when sent", which the
   result lists, and the delivery assumption names this run now. To
   have it without the option, `Bury` would have to put the `DOWN`s
   (and `EXIT`s) for processes of other nodes on their way also
   without the option: every scenario with a monitor between nodes
   (every call to another node has one) would get more states. Not
   done.
2. **The exit signal of a link** in the same place. Without
   `async_signals`: the `EXIT` message of a peer that traps exits is in
   its mailbox in the step of the death, and an exit signal for one
   that does not stops every other step until it has arrived (`Calm`),
   so `Disconnect` never meets one: the reason of the death only,
   where the nodes showed `noconnection` (29 of 30). With
   `async_signals` a link to a process of another node is refused
   (`remote links, exit signals and stop requests are not modelled`;
   the kernel's comment there names this very case), so the kernel
   says nothing wrong. To allow it, `Disconnect` would turn `"link"`
   entries over the link as it turns `"down"` now, and the refusal of
   `link` could go; `unlink` between nodes with the option is a matter
   of its own. Not small, not done. The test has the three facts (the
   model's `normal`, the refusal, and what the nodes may show).
3. `Process.exit/2` to a process of another node is refused with and
   without the option, so "an exit signal that was sent and is lost
   with the link" does not come up.

More than the BEAM has: nothing new. (Older, and seen again here while
writing the programs: with `async_signals` a monitor request for a pid
has no place among its sender's messages to OTHER processes of that
node. A first version of the fixture had alice tell bob, not the
worker, that she watches; the model then had `noproc` too, the worker
ending before the request arrived, which one connection does not
have. The fixture tells the worker, whose line the request is in.)

### Argued only

- That the `DOWN` was still in bob's node's queue, behind the large
  message, when the link went (`backlog_cuts`): this is the reading of
  the source. Seen is the outcome: bob had the worker's `DOWN`, then
  took the link away, and alice was told `noconnection`.
- `noconnection` with nothing ahead of the `DOWN` (`ends_cuts`): the
  model has it, the nodes showed `normal` 30 of 30 here and 30 of 30
  in step 120. The source does not rule it out (nothing flushes).
- `async_signals` has no counterpart to switch on; what the nodes show
  is compared with the outcomes of the check with the option.

### The tests

`test/step122_down_in_transit_test.exs`, 8 tests. What the model has:

| program | without `async_signals` | with `async_signals`, kernel before | with, now |
|---|---|---|---|
| `watches` / `backlog_cuts` | `normal` | `normal` | `normal`; `noconnection` |
| `watches` / `ends_cuts` | `normal` | `normal` | `normal`; `noconnection` |
| `watches` / `ends` (no link goes) | `normal` | `normal` | `normal` |
| `watches_tells` / `ends_cuts_late` (alice has the `DOWN`) | `normal` | `normal` | `normal` |
| `asks` / `serves_cuts` | `normal` | `normal` | `normal`; `nodedown` |
| `links` / `ends_cuts`, `backlog_cuts` | `normal` | refused | refused |

(Distinct states with the option, before and now: 166 and 178, 104 and
110, 99 and 99, 122 and 122, 146 and 158.)

The real runs of a monitor and of the call are asserted to be among
the outcomes with `async_signals`; the two controls to be `normal`;
the runs of a link to be `normal` or `noconnection` (the model has the
first only, see 2 above).

### Controls

The kernel of before (`GLA_PRIV`, the files of `4440f06`) and this one,
the same test files one after the other, one at a time, `GLA_STATES`
compared line by line. The Elixir side (with the new text of the
delivery assumption) was the same for both.

28 test files as `mix test` runs them (no `:slow`): step 0 and steps
83, 88, 89, 90, 91, 92, 94 (both), 96, 97, 98, 99, 101, 102, 103
(both), 104, 105, 107, 108, 109, 110, 111, 116, 117, 119, 120. Every
test passes with both kernels (329 tests each). Step 0 writes no line
(its hand models are not run by `Check.run`). 344 checks with each
kernel in the 27 others; 332 lines are the same (name, kind,
generated, distinct). The 12 others, all with the same kind:

- 8 are fuzz modules whose names are drawn anew each run (7 of step
  103's node identity, 1 of step 94's translation fixes); their counts
  are the same.
- 4 are step 92's (Highlander: `kill_named` 6870 and 7025 distinct,
  `part_named` 77428 and 77417, `part_two` 248 and 251,
  `solo_kill_two` 197 and 185), the four whose counts are not the same
  from run to run with one kernel (steps 119 and 120; 4 TLC workers,
  the search stops at the counterexample). The file does not use
  `async_signals`, so the changed lines are not reached there.

So no check of these files has other counts for the change. That is
what is to be expected: without `async_signals` an entry of five
elements and kind `"down"` that is over a link is a `noconnection`
already, and the checks with the option in these files (steps 99,
105, 117, 119, 120) have no death whose `DOWN` is on its way when a
link goes. The only checks that differ between the two kernels are
this step's own with the option (the table above).

No expectation of a test that was there before this step is changed.

### Found on the way, not changed

- Without `async_signals` the run is missing, and real nodes show it
  (1 above).
- The exit signal of a link: missing without the option, refused with
  it; real nodes show `noconnection` (2 above).
- `NodeDown`: nothing to change that a check could reach (above).
- With `async_signals` a monitor request for a pid is not ordered with
  its sender's messages to other processes of that node (above; older
  than this step).

## Step 123: the steps of a node together with signals looked up on arrival

Step 119 made every run with a signal to `{name, node}` fail
`GlaNodeStepsOk` (`\A d \in sys.doomed : Len(d) = 5`), step 120 the same
for a monitor of a pid of another node whose process is gone: the
scenario was checked again with the steps apart. That conjunct is
taken out, with nothing in its place. The others stay, so a call to
another node, a link between nodes, `:global` and a node that stops
still fall back. `priv/tla/GlaKernel.tla`: one line, and the comment
above `GlaAlone`.

### The argument

As in step 105: a step of p with the steps apart is H L1 .. Lk E, and a
step x that comes between H and E is moved to before H. So x must
commute with H and every Li. What the new kinds of x read and write:

| step | reads | writes |
|---|---|---|
| the sender's, that makes the entry of seven (an E) | names and lives of the other node (`NameCarrier`, `FarGone`), `sys.place`, the sender's own entries of `sys.doomed` | `sys.doomed` |
| `ReapNamed` | `sys.doomed`, `sys.connecting`, names and lives of the node it arrives at, the length of the receiver's mailbox | the end of that mailbox, `sys.mons`, `sys.doomed` |
| `Reap` of the answer of six | as a `DOWN` of five, which the argument had | the end of the asker's mailbox, `sys.doomed`, `sys.als` (with an alias on the node `GlaAlone` is false there) |
| the monitor of a dead pid | the first row with `~Alive(pid)`; nobody is found when it arrives | as the first row |

H and the Li write p's frame, dictionary and state and its node's
tables, and take one message out of p's mailbox. They write no name, no
life and nothing of `sys.doomed`, `sys.mons` or `sys.connecting`.

Looked for, as a way it could fail:

- **Names read inside a step taken together.** `Process.whereis/1` is a
  call of the kernel that can go first; it reads names, and none of the
  steps above writes one. `alive?`, `register` and `unregister` end a
  step and never go first.
- **Names written without a call.** An `init/1` that fails gives its
  name up where its step ends. That is an E. Registries and `:via` names
  are kept in tables, which an Li does write, but `FarName` asks for an
  atom, and that is looked up in `sys.reg`.
- **The bound of the mailbox.** `ReapNamed` stops the check where `Reap`
  does: a message that came after H, put before it, can find the mailbox
  full. The check is then inconclusive, as before for any message.
- **The order.** `NotBefore`, `Passed` and `PosIn` read `sys.doomed` and
  `sys.place` only.
- **Somebody on the node wakes up.** A named message can be for a
  process that sleeps: a sleep takes no message.

No counterexample was found.

### Apart and together

Every check of the two- and three-node files (27 files, no `:slow`)
with this kernel, once with `GLA_NODE_STEPS=0` and once with `=1`
(`GLA_OUTCOMES`, `GLA_STATES`). 330 have the same name in both; nine or
so fuzz modules on each side have names drawn anew, and a few checks of
step 110's and 116's tests ran on one side only, because the forced
setting fails an assertion before them. Of those that can be compared,
every one has the same verdict, the same property and the same ends of
runs.

48 of them fell back with the kernel before only for the conjunct (the
same tests, `GLA_NODE_STEPS=1`, the old files). Together they have
298 642 distinct states apart and 190 545 together.

| scenario | distinct apart | distinct together |
|---|---|---|
| `group_two_hello` / `_hello_in_order` | 3 854 / 2 586 | 1 487 / 1 008 |
| `group_two_join` (also `_original`, two mutants) | 4 415 | 2 003 |
| `group_two_leave` (also two mutants) | 5 246 | 2 603 |
| `group_two_death` | 5 648 | 2 969 |
| `group_three_found` | 11 798 | 4 937 |
| `group_three_line_join` | 31 176 | 13 651 |
| `group_three_line_link_goes` / its mutant | 18 229 / 18 235 | 7 575 / 7 580 |
| `group_three_withdrawn` / with the law that fails | 35 542 | 17 113 |
| `group_three_line_conflict` (`:slow`, run by itself, not in the sums) | 102 806 | 49 870 |
| `group_restart_settled` | 7 727 | 6 599 |
| `group_ack_ready_mutant` | 934 | 874 |
| `group_issue32_no_kill` | 11 123 | 11 118 |
| `group_data_proc_issue32_no_kill` | 7 277 | 7 187 |
| `group_data_proc_join_staggered` | 2 006 | 1 946 |
| `group_data_proc_join` | 69 376 | 69 376 |
| step 119's, 18 checks | 38 to 692 | the same |
| step 120's, 7 checks | 36 to 84 | the same |
| step 110's `linked` | 152 | 152 |
| `named_together_juggle` (new, 8 ends) | 779 | 706 |
| `named_together_beside` (new, 3 ends) | 219 | 171 |
| `named_together_dead` (new, 2 ends) | 59 | 47 |

Steps 101's and 102's Group scenarios still fall back (a node stops).

What this evidence is worth. Where a count is the same, nothing was
taken together, and equal ends say nothing about the argument: that is
all of step 119's and 120's own scenarios. Group's have a gain, but
nearly all have one end. The three new scenarios were written for that
reason: several ends, and work that is taken together or first on the
nodes that send and receive. For a mutant that a law finds
(`withdrawn_law`, `ack_ready_mutant`) only the verdict and the law are
compared, as no ends are collected.

### That the tests can tell

A copy of the kernel in which `register` and `unregister` go first too
(added to `GlaLocalOps`), so that names do change in a step that goes
first: `juggle` and step 119's `sends_now` both pass `one_outcome` with
the steps together and have a counterexample with them apart. The other
seven tests of the file pass on that copy.

### Controls

The kernel of before (`GLA_PRIV`, the files of `4440f06`) and this one,
28 test files with the default tags and no setting forced,
`GLA_STATES` compared line by line: 346 and 344 checks, 330 lines the
same. With this kernel every test passes; with the old one the four
fail that now say the steps stay together. The other lines, all with
the same kind:

- 9 fuzz modules on each side, names drawn anew; as a multiset their
  counts are the same.
- `group_two_leave_steps_together`: 5 246 distinct with the old kernel
  (it fell back), 2 603 now. This is the change.
- `node_steps_110_linked_watched` (two checks): with this kernel only;
  the old one fails an assertion of the test before them.
- Highlander's four (step 92) whose counts differ from run to run (step
  119). They do not ask for the option, and without it the conjunct is
  not looked at.

### Argued only

- The commutation itself: no proof. The searches compare ends, not runs.
- Group's `:slow` scenarios were not compared, but for
  `line_conflict`.
- States between two uses are not visited, as before.

## Step 125: Group's two repair paths, and a probe whose answers are lost

Two items steps 98, 102 and 111 left open. test/step125_group_repair_paths_test.exs;
fixtures group_withdrawn_steps.ex (the steps, for the model and for real
nodes), group_withdrawn.ex, group_withdrawn_peer.ex, group_lost_hello.ex.
Group is 054b6cc. Nothing in the kernel or in `lib/` changed.

### 1. A registration that was taken back, by the journal and by a snapshot

Two nodes without a link. a registers "k" at 1000, b registers it at
1100 and unregisters it at 1200, the link is made at 2000, both are read
from 3000 on. Three scenarios, the cases 4 to 6 of
docs/upstream_repro/group/withdrawn_registration.exs:

| scenario | journal keeps | after the unregister | a is repaired by |
|---|---|---|---|
| `journal` | 2 records | nothing | b's journal (2 records) |
| `snapshot` | 2 | another process of b joins "other" and leaves it | a snapshot |
| `long_journal` | 65 536, the default | the same as `snapshot` | b's journal (4 records) |

The path is counted in a's shard. `Data.ensure_replica_cursor/3` is
called in one place, the line before the records of a peer's journal are
applied (replica.ex:4735); `Data.begin_replica_snapshot_install/4` in
one, the commit of a snapshot (replica.ex:4649). Each is replaced by the
original with a count, and `cover_finally:` asks for the path the
scenario is about: at least one run of journal records and no snapshot
(`a_by_the_journal`), or the other way round (`a_by_a_snapshot`).

The law is the same entry in every scenario,
`GlaPlus.Laws.live_owner_kept/4`: who registered "k", was answered :ok,
lives and did not give it up has it at the end, on both nodes. b gave
its registration up, so the law is about a. It says nothing of a path.

| scenario | distinct | generated | TLC | path | the law | end (one each) |
|---|---|---|---|---|---|---|
| `snapshot` | 18 571 | 40 220 | 27 s | snapshot, reached | holds | a has "k" on both nodes and is sent nothing |
| `journal` | 14 577 | 36 622 | 25 s | journal, reached | false | "k" is nobody's; a is sent `{:group_registry_conflict, "k", _}` |
| `long_journal` (`:slow`) | 14 641 | 36 717 | 30 s | journal, reached | false | as `journal` |

`node_steps: :together` in all of them, and it was not given up. In a
check that stops at the counterexample the entry of `cover_finally:` is
"not known", so the journal scenarios are run twice: without the law (a
pass, one end, the entry reached) and with it.

So the journal path breaks the law and the snapshot path does not. The
steps of `snapshot` and `long_journal` are the same; only the length of
the journal differs. The counterexample is the run of step 98: the
record of b's registration is decided against a's claim and a's is
retired, before the next record, b's unregister, is applied.

Real nodes: the same steps by `GlaPlus.TwoNodes`, the whole of Group
through its public functions, the path by a call trace of
`apply_received_replica_records/3` and `commit_snapshot_transfer/5`.
7 of 7 runs of each scenario had exactly the model's end, every answer
and both nodes' counts. (A run before those had it too, but the test
failed: the count of b written down first was one run of records, and
it is two. The model said two as well. b applies a's registration, and
then its end, which a writes when it has lost the key.)
`TwoNodes` links the nodes itself; the fixture takes the link (with
`auto_connect: false`, so that no send makes it again), sends to the
other node and checks that there is still no link. (The seven runs were
made before `TwoNodes` had that option, with `dist_auto_connect` set to
`never` by each node at run time.)

### 2. A probe whose answers are lost

When a hello or "ready" is sent again, read in replica.ex:

  * the turn of the anti-entropy timer sends `peer_connect` again to a
    node without a route or with a probe pending
    (`probe_replica_peers/1`, :3764), with the same epoch;
  * a `peer_connect` is answered with a hello when its epoch is new or
    the answer is "not ready" (:1226), and always with
    `peer_connect_ack`. A repeated probe that is answered "ready" gets
    no hello;
  * a "ready" that finds no route asks for the hello with
    `replica_hello_request` (:1308), and a request with a new token is
    answered with one (:1054);
  * a heartbeat of a node whose authority is not known asks too (the
    last clause at :1005). When the authority is known and only the
    lane's view is gone it does nothing.

A send is lost when `:erlang.send_nosuspend/3` answers `false`, the link
being busy (:3259, :3271). A hello so refused is not noted as sent. A
message that is lost with the link itself is no case: `nodedown` clears
everything and the next `nodeup` begins again.

After a first contact the heartbeat is a second way to the hello. The
case in which only the "ready" helps is the one Group's changelog has
for 0.3.1: a lease ends on one lane while another lane of the node
keeps the authority. That needs two shards a node.

The scenario: step 109's two nodes with Data and two shards each, the
shards 1 held from 500. The right client joins "room" at 100. The left
shard 0 is told at 500 that it is 20 s later (the lease is 15 s). Its
turn at 1000 ends the lease and probes with epoch 1. The right shard 0's
link is busy for three sends from 600 on, and these are its answers to
that probe: hello, heads, "ready". The left shard has three turns, the
right one two; `schedule_anti_entropy/1` is replaced by itself with a
number of turns, so a run ends and no bound cuts it. The shards note
what they send. The law (`member_on_both/1`): the right client, which
joined and lives, is in "room" on both nodes at the end.
`cover_finally:` has `lost` (the hello and the "ready" were refused) and
`made_again` ("ready" was sent after that, the left shard asked for the
hello, and the right one sent it).

| check (all `:slow`) | distinct | generated | TLC | result |
|---|---|---|---|---|
| the code | 12 355 | 32 522 | 176 s | pass, exhaustive, one end; `lost` and `made_again` reached |
| the link never busy | 21 756 | 56 596 | 175 s | `:not_covered`: the law holds, neither entry is reached |
| copy without the request | 10 956 | 29 749 | 185 s | the law is false: the left node has no member and no route |
| the same copy, until the right lease ends too | 18 751 | 46 742 | 113 s | pass, exhaustive |

The second row is what step 111's scenario was: a law that holds while
nothing was sent again. It is no pass now.

The copy has `false and` before the condition of `route_missing?`
(:1308), which is Group as its changelog describes it before 0.3.1. The
probe is repeated in every turn and answered "ready" every time; the
right shard's heartbeats arrive and change nothing.

The last row bounds that. The left shard has no route and so sends no
heartbeat, and the right shard's lease of the left node ends in its
turn. When the right shard is told so, it probes, both send hellos, and
the member is back at the latest one turn later. So on the copy the lane
is gone for about a lease, not for good, in this scenario. Group's
changelog says "never recovered"; what else was there when that was
seen is not known here, and the copy was not run on real nodes.

### What was run and what was argued

Run: every number above, on a machine with other searches beside it (the
times are only an order). The default tests of the file (three searches,
three runs on real nodes) take 93 s; the `:slow` ones are the group
`group125` of scripts/slow.sh.

Argued only:

  * that the two counted functions are called where it says (grep of
    Group's source);
  * that after a first contact a heartbeat brings the hello without the
    request (read in the clause for `replica_heartbeat`, not run);
  * that a link is busy for exactly three sends. It is one of the things
    a busy link can do, chosen by the scenario and not searched for. The
    time of the lease is told to the shard, as in steps 104 and 109;
  * item 2 on real nodes: not run here. Group's own
    test/replica_ack_test.exs ("a ready ACK without a route asks the
    receiver for its hello") makes the same loss on real nodes by hand.

Not looked at: the registrant that is killed instead of unregistering on
the snapshot path, a conflict with requests while a snapshot is on its
way (the worker of a snapshot runs in the shard here, as in step 97),
the shards 1 free in item 2, and losses on lane 1.

Nothing was filed. Whether an owner should lose its key to a
registration that has ended is Group's maintainers' to say.

## Step 124: what another node is told of a death is on its way, without `async_signals` too

Step 122 gave the model the `DOWN` that is lost with the link, with
`async_signals` only. In the default mode a death and its `DOWN` (and
`EXIT`) on another node were one step, so the default mode could pass a
law that real nodes break. Now the two are signals on their way in both
modes. Signals inside a node are as they were.

### The BEAM

Read in the emulator's source at `OTP-28.5.0.1`, `erl_process.c`
(beside what step 122 has). A process that ends goes through phases
(`erts_continue_exit_process`, line 14231 on): its links, its monitors,
and after them `DIST_LINKS` and `DIST_MONITORS`. It can be taken off
its scheduler between any two entries. In the first phases a watcher
of its own node is told at once, and one of another node only when the
reason is an immediate term (an atom such as `:normal`: sent in its
place among the others, line 13860 on); with any other reason those of
other nodes are put aside (`dist_monitors`, line 13882) and told in the
last phases.

So there are two ways in which a process of the dead one's node can act
on the death before the other node knows of it: the `DOWN` is in the
connection's queue (step 122), or it has not been sent yet. In the
second case a link that goes means that nothing is sent at all
(`erts_proc_exit_handle_dist_monitor`, `NOT_CONNECTED`), and a message
to the watcher is ahead of the `DOWN` also on one connection.

### The model

`priv/tla/GlaKernel.tla`; no new variable or field, nothing new read
from the generated module (the hand models are unchanged).

- **`Bury`**: a `DOWN` for a watcher on another node is the entry of
  `sys.doomed` that `async_signals` makes (five elements, kind
  `"down"`, from the process that ended, behind what it sent to that
  watcher). The exit signal of a link to a process of another node is
  an entry of a kind of its own, `"farexit"`, made whatever the reason
  is. `FarNews(d)` is true of both. The others are delivered in the
  step, as before.
- **Others run meanwhile.** `Calm` waited only for kind `"link"` and
  still does. `Bury` waited for everything on its way (`HardDoom = {}`)
  and now lets `FarNews` be: a second process can end while the news of
  the first is on its way. It still waits for messages and requests
  (below, what is missing).
- **`Reap`** delivers (unchanged): a `DOWN` goes into the mailbox and
  ends the monitor's alias then, not at the death; an exit signal is an
  `EXIT` message, or ends the process, by whether it traps exits when
  the signal arrives.
- **`Disconnect`** turns `FarNews` over the link into `noconnection`
  (`FarCut`): step 122's rule, and the same for `"farexit"`. So a
  process that does not trap exits and is linked to one that ended with
  `:normal` can be ended by the link that goes.
- **`NodeDown`** does the same for the news of a death on the node that
  stops. Step 122 left it because no check could reach it; now one can.
- **`unlink`** drops a `"farexit"` that is on its way; `link` while one
  is on its way does nothing (the link is still the caller's).
- What a process that is buried was to be told is dropped (nobody hears
  it), which saves states.

What it meets, and why it fits:

- *A call to another node* (step 117): the `DOWN` of the call's monitor
  was an entry already when the link or the node went, so the caller's
  steps ask for one that is on its way (`FarDownDue`). A caller with a
  reply waits until it is in and drops it. That loses no run: it can
  arrive at once, and the caller drops it in any case.
- *`demonitor`* waits for a `DOWN` on its way and then, with `:flush`,
  takes it out of the mailbox. On the BEAM the monitor can be taken
  away first; with `:flush` the caller cannot tell. Without `:flush` it
  can: see the last section.
- *Supervisors, gen_servers that monitor*: they see messages of a
  mailbox, as before.
- *Late names, dead pids* (steps 119, 120): entries of seven and six
  elements are not `FarNews`; a death still waits for them.
- *One node*: `Remote` is false without `nodes:`, every set and
  condition is the one of before.

No run of before is lost: the entry can arrive right after the burial
(a link that is being made is made first; nothing else holds it back).
Argued, not checked by a comparison of runs.

### Why not only when a link can still go

The cheaper variant asked for was: an entry only where the scenario can
still lose the link, else deliver at once. It is not sound. The `DOWN`
that is late matters without any cut: bob hears of the death and tells
alice, and alice has his message before the `DOWN`. Real nodes show
that 20 of 20 (`told` / `tells`), on two nodes and over a third one.
The variant would have the run only where a cut is possible elsewhere
in the program. And it is not needed: the full rule costs little
(below). It was not built.

### Seen on real nodes

`test/step124_down_on_its_way_test.exs`, fixture
`test/fixtures/down_on_its_way.ex`; the same functions in the model and
on `:peer` nodes, three times each in the test; the counts are from 20
runs each outside it (OTP 28.5.0.1, one machine, other checks running).
"Slow": the worker ends with `{:shutdown, :bye}` (no atom) and has
300000 local monitors, so telling its own node takes some milliseconds
(14 ms between the first and the last `DOWN` in one run); in the model
it has none. "Large": 64 MB ahead on the connection.

| program | kernel before | model now | real nodes, 20 runs |
|---|---|---|---|
| `told` / `cuts`: slow, bob takes the link away at his `DOWN` | the reason | the reason; `noconnection` | 20 `noconnection` |
| `told` / `tells`: slow, bob tells alice at his `DOWN` | `DOWN` first | `DOWN` first; bob's message first | 20 bob's message first |
| the same on three nodes, told through b | `DOWN` first | both | 20 told first |
| `watches_two` / `two_end`: large, two workers end, the link goes | both `normal` | each `normal` or `noconnection` | 20 both `noconnection` |
| `stops` / `tells`: slow, alice stops the node when she is told | the reason | the reason; `noconnection` | 18 `noconnection`, 2 the reason |
| `told_link` / `cuts`: a link | the reason | the reason; `noconnection` | 20 `noconnection` |
| `told_link` / `tells`: a link | `EXIT` first | both | 20 bob's message first |
| `helper_links` / `cuts_tells`: a link, no `trap_exit`, large, the worker ends with `:normal`, the link goes | lives | lives; ended with `noconnection` | 20 `noconnection` |
| `helper_links` / `normal_tells`: the same, no link goes | lives | lives | 20 lives |
| `unlinks` / `tells_pongs`: alice unlinks when she is told | the `EXIT` was there | it was there; none | 20 none |
| `links_again` / `tells`: alice links again when she is told | first `EXIT`: the reason | the same | 20 the reason |
| `unwatches` / `tells_pongs`: `demonitor` with `:flush` when told | no `DOWN` | no `DOWN` | 20 no `DOWN` |
| `last_word` / `last_cuts`: the worker's last act is a large message to alice, the link goes | the message, `normal` | the message, and `normal` or `noconnection` | 20 no message, `noconnection` |

The last line is what is still missing without `async_signals` (with it
the model has the nodes' outcome).

In two more programs tried first (a worker that ends with `:normal`
and the same crowd of monitors, made after alice's) the nodes showed
the old outcome only, 2 of 2 each: alice was told in her place in the
line, before the crowd.

### Outcomes that changed

Of the checks that were there before this step, only step 122's have
other kinds or outcomes, and each is one real nodes show (step 122's
table):

| check (no `async_signals`) | before | now | real nodes (step 122, 30 runs) |
|---|---|---|---|
| `watches` / `backlog_cuts` | `normal` | and `noconnection` | 30 `noconnection` |
| `watches` / `ends_cuts` | `normal` | and `noconnection` | 30 `normal` there; `noconnection` with a slow worker, above |
| `links` / `backlog_cuts` | `normal` | and `noconnection` | 29 `noconnection`, 1 `normal` |
| `links` / `ends_cuts` | `normal` | and `noconnection` | 30 `normal` there; `noconnection` with a slow worker, above |
| `asks` / `serves_cuts` | `normal` | and `nodedown` | 28 `nodedown`, 2 `normal` |

Their kind goes from pass to a counterexample of `one_outcome`. Step
122's test has the two outcomes now. No other expectation is changed.

### Controls

The kernel of before (`GLA_PRIV`, the files of `14afb69`) and this one,
the same test files one after the other, one at a time, `GLA_STATES`
compared line by line.

28 test files as `mix test` runs them (no `:slow`): steps 83, 88, 89,
90, 91, 92, 94 (both), 96, 97, 98, 99, 101, 102, 103 (both), 104, 105,
107, 108, 109, 110, 111, 116, 117, 119, 120, 122. Every test passes with
the kernel of before; with this one all but three of step 122's (the
table above). All files together took 3162 s with the kernel of before
and 3096 s with this one, with other programs running: no difference
that can be told from the noise. 320 checks have the same kind and
counts (fuzz modules with names drawn anew, 10 in each run, are the same
but for the name). Of those that differ, without step 122's:

| check | kind | distinct, before | now | |
|---|---|---|---|---|
| step 92 `stop` | pass | 1488 | 1552 | 1.04 |
| step 92 `stop_named` | pass | 3784 | 4040 | 1.07 |
| step 92 `kill_named`, `part_named`, `part_two`, `solo_kill_two` | counterexample | 6460, 77395, 250, 200 | 8973, 77428, 246, 195 | not comparable (4 workers, the search stops at the counterexample; steps 119, 120) |
| step 96 `cut_plain` | pass | 136 | 142 | 1.04 |
| step 105 `ended`, apart and together | counterexample | 176 | 198 | 1.12 |
| step 110 `linked`, apart and together | counterexample | 152 | 168 | 1.11 |
| step 110 `linked_watched`, apart and together | counterexample | 102 | 118 | 1.16 |
| step 117 `noproc` | pass | 50 | 52 | 1.04 |
| step 119 `monitor` (two checks) | counterexample; pass | 604; 68 | 612; 72 | 1.01; 1.06 |
| step 119 `monitor_line` | counterexample | 692 | 700 | 1.01 |
| step 119 `restart` | counterexample | 400 | 410 | 1.02 |

Step 122's own: 1.07 to 1.25 without `async_signals`, the same with it.
**Every Group check (steps 90, 94, 97, 98, 101, 102, 104, 109, 111) has
the same counts**: no process of these scenarios that another node
watches ends by itself, so the rule is not reached.

Kinds and outcomes: the 8 files above with a difference or with
monitors between nodes (steps 92, 96, 99, 105, 110, 117, 119, 120) were
run again with both kernels and `GLA_OUTCOMES` (kind, property, whether
the steps were together, the number of ends of runs and a hash of
them): the 169 lines are the same, so the additional states lead to
the same ends. Where a check collects no ends the line says the kind
and the property only.

The slow groups, `--seed 0`: group97 11 checks, 765 s with this kernel and
762 s with the one of before; group94 17 checks, 1684 s and 1689 s. The passes have the same
counts; a few counterexamples differ by at most 15 states (where the
search stops).

On one node: steps 16, 36, 67, 74 and 95 (monitors, links, tasks,
`async_signals`), 102 checks, the same counts with both kernels.

With the kernel of before 11 of the 13 tests of this step fail; the two
that pass are "linked again" and "the monitor is taken away", which have
one outcome with both.

All of the above was before the commit was put on `main` with steps 123
and 125. After that, steps 0, 94 (both), 105, 110, 117, 119, 120, 122,
123, 124 and 125 pass; and for steps 94, 123 and 125 the kernel of
`main` (`c6b7cb7`) and this one have the same counts in every check but
step 123's `monitor_line` (692 and 700 distinct, apart and together).

### What is still missing, and what is more

Less than the BEAM has:

1. Without `async_signals` a death still waits for the **messages and
   requests** that are on their way (`Bury`; not for the news of other
   deaths). So the last message of a process that is lost with the link
   behind its death is a run with `async_signals` only; real nodes: 20
   of 20 (`last_word`). The same rule keeps step 119's `restarts` out of
   the default mode. `Bury` could let messages to other nodes be as it
   lets `FarNews` be; this was not tried or measured. The assumption
   says it.
2. `demonitor(ref)` **without `:flush`** (and with `:info`) after the
   caller has heard of the death some other way: on the BEAM the monitor
   is still there, `:info` is true and no `DOWN` comes; the model lets
   the `DOWN` arrive first, so it is in the mailbox and `:info` is
   false. Older than this step (with `async_signals`, and step 120's
   window). Argued, not run on nodes.
3. With `async_signals` a link to a process of another node is refused,
   as before. With `"farexit"` the reason step 122 gave for it
   (`Disconnect` left the exit signal alone) is gone; what else the
   option needs for links was not looked into.
4. Timers and the clock wait until nothing is on its way (`Settled`), as
   they do for messages.

More: the news of a death has no place among the messages of OTHER
processes of that node, so in the model bob's message can be first also
where the dead process told the other node in time and the one
connection keeps that order (reason an atom, nothing slow). The
outcome is one the nodes have with another reason or another moment of
the scheduler.

### `node_steps: :together`

Step 123 (on `main` since this step was begun) took "every entry has
five elements" out of `GlaNodeStepsOk` and wrote the argument above
`GlaAlone`. What this step adds to the steps x of that argument:

| step | reads | writes |
|---|---|---|
| `Bury` of a process of another node | its status, heap, links, monitors, who of its watchers is alive, `sys.doomed` | `sys.doomed`; nothing of p's node (before this step: the end of a mailbox there) |
| `Reap` of its `DOWN` | `sys.doomed`, the mailbox's length | the end of the mailbox, `sys.doomed`, `sys.als` (with an alias on the node `GlaAlone` is false) |
| `Disconnect` with `DOWN`s on their way | `sys.doomed` | `sys.doomed` |

None of it is written or read by an H or an Li (a step's beginning and
its stretches between uses of tables) or by a step that goes first, and
news on its way holds no process back. So the argument covers the
`DOWN`, and Step 123's removal stands.

It does not cover `"farexit"`: that can end a process, which no x of the
argument does. The conjunct "no link between processes of two nodes" is
enough for it: `Bury` makes one only from such a link, only `link` (a
step of its own, never one that goes first) puts one into `sys.links`,
and there is none at the start; so the state with the link, earlier in
the same run, has failed the invariant, and the check is done with the
steps apart. `GlaAlone` and the invariant name the kind too now; that
changes no check. All of it argued; the comment in the kernel has it.

Seen: steps 94 (both files), 120, 122, 123 and 124 with
`GLA_NODE_STEPS=0` and `=1` (`GLA_OUTCOMES`): 79 checks with the same
name in both, every one with the same verdict, property and ends of
runs; none that ran on one side only but fuzz modules with names drawn
anew. 18 of them have fewer states together. The tests that fail under
a forced setting (11 with 0, 3 with 1) are ones that assert the setting
itself, or fewer states than the check with the steps apart. New for
this step: `works` / `works_cuts`, a `DOWN` on its way while both nodes
use a table, a persistent term and a new reference: four ends, the same
apart (190 distinct) and together (167).

## Step 126: a death does not wait for the messages that are on their way between nodes

Step 124 put the news of a death on its way. The burial of the process
still waited until all messages and requests on their way had arrived
(without `async_signals`), so the last message of a process was never
lost with the link behind its death, where real nodes lose it 20 of 20.
Now the burial waits for signals inside a node only. `demonitor` while
the `DOWN` is on its way (item 2 of step 124's "Found") is settled too.

### The rule

`priv/tla/GlaKernel.tla`; no new variable or field, nothing new read
from the generated module (the hand models are unchanged).

    OnWire(d) == \/ FarNews(d)
                 \/ d[4] \in {"mail", "monitor", "down"} /\ d[3] \in Procs /\ Remote(d[3], d[1])

`Bury(p)` without `async_signals` asks `\A d \in HardDoom : OnWire(d)`
(it was `FarNews(d)`). `"link"` and `"exit"` still come first, between
nodes too: they take effect at once, or are `:global`'s. With
`async_signals` nothing is asked, as before.

### What the wait was protecting

| what is on its way when p ends | what happens now |
|---|---|
| a message or a request to p | nobody gets it: it leaves with the burial (`WithoutFor`), as a message that arrives at a dead process does |
| the news, an answer of six elements, to p | the same |
| a message or a reply of p | stays; p's `DOWN` and exit signal are behind it in the watcher's line (by position) |
| a signal of p to a name (seven elements) | stays, and p's news to any process of that node waits for it (`LastNews`, `NotBefore`): any of them may be its receiver. New, and needed: position keeps the carrier's line only |
| a monitor request of p to a name | nobody's: it leaves with the burial |
| a signal to a name that p carries | stays. The carrier is only the process by whose node the entry is found; `ReapNamed` looks the name up and does not find a dead process; another can have taken it |
| an answer of six elements from p as a carrier | stays, as before |
| entries in `before` of a signal to a name | `WithoutFor` takes out the pairs of lines that have left; otherwise that signal would never arrive |
| a call to p from another node | the request leaves; the `DOWN` has the reason |
| a call of p | the reply finds p dead and is dropped (`FarReplyLands`) |
| a message through an alias that p's `DOWN` ends | below |
| process slots | a process that has ended is never used again (`Spares`), so a pid on an entry names one process for the whole run |

The wait also hid five things that had to be put right with it:

1. **A message through an alias that has ended** stayed in the mailbox
   marked, and the next `receive` could take it. It is dropped on
   arrival now, as `erl_proc_sig_queue.c` does (line 6033: the alias is
   looked up when the signal is handled). Older than this step: without
   any death, `alias`, `unalias`, an empty mailbox, and then the message
   was a run.
2. **A link to a process of another node that is gone** gave `noproc`
   at once, ahead of everything. The last message of that process can
   be on its way now, and on the BEAM the `noproc` is that node's answer
   (`dist.c:2221`), behind it. It is a `"farexit"` with `noproc` now.
3. **The `noproc` for a monitor of a pid that is gone** waits for what
   that process sent to names of the node, as its `DOWN` does.
4. **A caller waited** for a `DOWN` that is on its way before it took a
   reply, gave up (`timeout`) or did `demonitor`. Step 124 argued that
   this loses no run, because the `DOWN` can arrive at once. It cannot
   any more when a message of the dead process is ahead of it. Nobody
   waits now; the `DOWN` is taken off its way (next section).
5. **`LateDown`** (the `noproc` of a monitor of a process of the own
   node that is gone) waited for all messages between nodes. It asks
   for `OnWire` as `Bury` does.

1 and the order of the named message against the `DOWN` with
`async_signals` were runs no node has, and are gone. 5 and the first
part of 4 were runs that were missing.

### `demonitor` while the `DOWN` is on its way

Read at `OTP-28.5.0.1`. `demonitor` (`bif.c:437`) looks the monitor up
in the caller's own monitors and takes it out; the answer is true when
it was there. A `DOWN` signal that is handled later and finds no
monitor makes no message (`erl_proc_sig_queue.c:6344` on). So until the
caller has taken the signal in, `:info` is true and no `DOWN` comes,
with and without `:flush`. The model had the `DOWN` first always:
`false` with `:info`, and without `:flush` a `DOWN` in the mailbox. Now
it has both runs (`DropDown`). The rule is the same inside a node with
`async_signals`.

### Seen on real nodes

`test/step126_last_message_test.exs`, fixture
`test/fixtures/last_message.ex`, three runs each in the test; the
counts are from 20 runs each outside it (OTP 28.5.0.1, one machine,
other checks running). "Large": 64 MB, sent without waiting for room.
Kernel before: without `async_signals`.

| program | kernel before | model now | real nodes, 20 runs |
|---|---|---|---|
| `last_word` / `last_cuts` (step 124): the worker's last message, large, then the link goes | the message, and `normal` or `noconnection` | and no message, `noconnection` | 20 no message, `noconnection` |
| `sends_late` / `hears_death`, three nodes: a large message of a; a process of c ends; was the message there at its `DOWN`? | there | there; later | 20 later |
| the same for the `noproc` of a process of the own node (`hears_noproc`) | there | there; later | 20 later |
| `asks_big` / `restarts`: a call with a large request; the server is killed, a new one takes the name | no `killed` with the request handled by the second | and that | 20 of 20 that |
| `asks_bye` / `serves_bye`: the server answers (large) and ends, the link goes | the answer | the answer; `nodedown` | 19 `nodedown`, 1 the answer |
| `boxes` / `last_to_box`: the last message goes to a name | there at the `DOWN`, or never | the same | 20 there |
| `boxes_gone`: the same for the `noproc` of a monitor made later, the name taken when alice is told of the death | never | there at the `noproc`, or never | 20 never; with a third node that tells alice: 20 there |
| `links_gone`, three nodes: a link to the dead worker | the message, then `noproc` | the same | 20 so |
| `unwatches_info` / `tells_pongs`: `demonitor(ref, [:info])` when told of the death | `false`, and the `DOWN` | and `true`, none | 20 `true`, none |
| `[:flush, :info]` | `false` | and `true` | 20 `true` |
| no options | a `DOWN` | and none | 20 none |
| `unwatches_last`, three nodes: `[:flush]`; was the worker's large message there? | there | there; later | 20 later |
| `unaliases` / `sends_alias` | got before `unalias`; never; after it | got before; never | 20 never |
| `works` / `works_cuts`: uses of a table, the last message, the link goes | four outcomes | and neither message nor reason | 20 that |

With `asks_bye` and a server that waits for room when it answers
(no `async_dist`) the nodes showed the answer 20 of 20.

On one node (a program outside the repository; the last one is in the
test with three runs): a caller that runs without a pause until another
process had its `DOWN` still had its own already taken in, 1000 of
1000. With 100000 monitors between the two, `[:info]` gave true and no
`DOWN` 19 of 20 (once false and a `DOWN`), and no options no `DOWN` 20
of 20.

### Outcomes that changed

Of the checks that were there before this step two have other outcomes;
none has another kind.

| check | before | now | real nodes |
|---|---|---|---|
| step 124 `last_word` / `last_cuts`, default mode | the message, with `normal` or `noconnection` | and no message with `noconnection` | 20 of 20 that outcome |
| step 119 `asks_restarted` / `restarts`, default mode | five ends | and `{:killed, 101}`: the call's monitor finds the first server, the first is killed, and the second has the name when the request arrives | 23 of 23 of that program the reply of the second (step 119). With a large request (`asks_big` / `restarts`, the same program otherwise): 20 of 20 the new outcome |

Both tests asserted that the outcome is there with `async_signals`
only. They assert it in both modes now.

### Controls

The kernel of before (`GLA_PRIV`, the files of `73d6c9b`) and this one,
the same files one after the other, one at a time, `GLA_STATES` and
`GLA_OUTCOMES` compared check by check.

33 test files with nodes or `async_signals` of nodes as `mix test` runs
them (no `:slow`): steps 83, 88 to 92, 94 (both), 96 to 99, 101 to 105
(103 both), 107 to 111, 116, 117, 119, 120, 122 to 126, and step 0. On
one node: steps 16, 36, 55, 66, 67, 74, 95. With this kernel all pass.
With the kernel of before three files have failures: step 119 (1), step
124 (1), both in the table above, and this step's (9 of 12; the three
that pass are the last message to a name on two nodes, the link to a
process that is gone, and the messages nobody gets).

Distinct states, where they differ (fuzz modules, whose names are drawn
anew, have the same counts):

| check | before | now | |
|---|---|---|---|
| step 92, the four counterexamples with 4 TLC workers | | | not comparable (steps 119, 120) |
| step 96 `link_dead` | 82 | 86 | 1.05 |
| step 105 `ring`, apart and together | 1185; 78 | 1213; 88 | 1.02; 1.13 |
| step 105 `order`, apart and together | 1395; 136 | 1556; 168 | 1.12; 1.24 |
| step 105 `reader`, `reader_law`, `sleeper`, `ended` | 178 to 700 | 194 to 716 | 1.02 to 1.09 |
| step 119 `monitor`, `monitor_line`; step 123 `monitor_line` | 612; 700 | 620; 708 | 1.01 |
| step 119 `restart` | 410 | 598 | 1.46 |
| step 122 `sync_backlog_cuts`, `link_backlog_cuts`, `call` | 108; 119; 50 | 142; 153; 60 | 1.31; 1.29; 1.20 |
| step 124 `two`, `helper_cuts` | 350; 337 | 572; 524 | 1.63; 1.55 |
| step 124 `last`, `links_again` | 106; 119 | 124; 123 | 1.17; 1.03 |

In a few more (step 117, 119, 120, 122, 124, and two of step 67 on one
node) only the number of generated states differs: nobody waits for a
`DOWN` any more. Everything else is the same, and so are all ends of
runs but for the two checks above.

### Group

In the files as `mix test` runs them (steps 94, 97, 98, 101, 102, 104,
109, 111, 125) all 42 checks have the same counts. Their processes are
killed while all is quiet (`:quiet`: the clock waits until nothing is
on its way), so the rule is not reached.

The slow groups, `--seed 0`:

- group94, 17 checks: the same but for one counterexample (67723 and
  67651, where the search stops); 1985 s before and 1808 s now.
- group97, 11 checks: 9 the same or at most 17 states apart. **Two grow
  by about three**:

| check | before | now | |
|---|---|---|---|
| `in_flight` (pass) | 276882 | 770610 | **2.78** |
| `mutant_any_generation` (counterexample) | 270420 | 815029 | **3.01** |

  The group took 757 s before and 1539 s now. Both are the scenario
  in which the shard is killed at the very moment it has sent and is
  being sent to. Same kinds, same ends of runs.

The other slow groups (98, 101, 104, 109, 111, 125) were not run.

### Is there a cheaper rule

Two narrower ones were tried on the two scenarios that grow; each lets
fewer deaths go before what is on its way, so each is sound and misses
more:

| the burial of p does not wait for | `in_flight` | time alone | `mutant_any_generation` | time alone |
|---|---|---|---|---|
| nothing but news (before) | 276882 | 254 s | 270419 | 244 s |
| everything between nodes (now) | 770610 | 825 s | 815032 | 763 s |
| only what is from or to p | 770610 | 732 s | 814966 | 807 s |
| only what is from p | 770610 | 690 s | 814963 | 751 s |

So the growth is the gap itself: the frames the dead shard has sent and
that arrive, in any order with everything else, after its successor has
started. A rule without it would be one without the last message. The
one rule that should not grow here, all but what p has sent, leaves out
what this step is for; it was not measured. The order "the burial first,
then arrivals" was thought through and not built: the states it leaves
out are reached by the arrival before the death, so it would save
transitions and no states.

Kept: everything between nodes. It costs the same here as the narrower
ones and has the runs of `restarts` and `sends_late` too.

### What is still missing, and what is more

Less than the BEAM has:

1. `"link"` between nodes (the `noconnection` of a link that went) still
   takes effect before anybody runs.
2. Timers and the clock wait until nothing is on its way (`Settled`),
   and a registry and a `:pg` scope hear of a death only then.
3. With `async_signals` a link to a process of another node is refused.

More:

1. The news of a death, and an arrival, have no place among the messages
   of other processes of that node (step 124).
2. With `async_signals` a monitor request for a pid has no place among
   the messages of other processes to the one that is watched: `noproc`
   where the BEAM has the reason (step 122; met again in two fixtures
   here, which take either).
3. A process that really ends with the reason `:noconnection`: its news
   may overtake what it sent to a name (`LastNews` tells by the reason).
   Fixed in step 148.

### `node_steps: :together`

The comment above `GlaAlone` has the additions. `Bury` happens with more
on its way now and takes entries out of `sys.doomed`; the arrival of a
message through an alias reads `sys.als`; `demonitor` writes
`sys.doomed`. None of these is written or read by an H or an Li or by a
step that goes first: `demonitor` and `link` are the end of a step and
not in `GlaLocalOps`. A `"farexit"` can come from `link` itself now, not
only from a link that was there; the state it is in fails
`GlaNodeStepsOk`, which names the kind. So the argument stands. Argued.

Seen: steps 94 (both), 119, 120, 122, 123, 124, 125 and 126 with
`GLA_NODE_STEPS=0` and `=1`: 134 checks with the same name in both,
every one with the same verdict, property and ends of runs. The tests
that fail under a forced setting (with 0: 1 of step 94, 1 of 119, 1 of
120, 9 of 123; with 1: 1 of 94, 2 of 123) assert the setting itself, or
fewer states than the check with the steps apart. New here: `works` /
`works_cuts`, the same five ends apart (276 distinct) and together
(243).

### Argued only

- That no run of before is lost: each entry can still arrive before the
  burial, or right after it.
- The last message to a name is ahead of the `DOWN` (and `noproc`) for
  whoever has the name: the order of one connection. The nodes never
  showed the other order; that does not prove it.
- What leaves with the burial (`WithoutFor`) has no effect when it
  arrives, so leaving early loses no run and no end of one.
- `async_signals` has no counterpart to switch on.

### Found, not changed

- `Process.alias`: a message that arrived before `unalias` and was not
  taken in can be received by the next `receive` in the model if that
  comes first; that run is the BEAM's when the caller took its signals
  in before `unalias` (seen on the nodes: never, 20 of 20).

## Step 127: fewer deliveries between nodes

Where do the states of the large scenarios with nodes come from, with
`node_steps: :together`, and which order need not be searched? Kernel
(`GlaFarSteps`, the part after `GlaDozeOk`), test/step127_fewer_deliveries_test.exs,
fixtures/fewer_deliveries.ex, support/fuzz_race.ex.

### Where the states come from

`group_three_found` (three shards, 4937 distinct, 9642 generated, steps
together, before this step). How many states are left when a part of the
state is not looked at:

| not looked at | distinct |
|---|---|
| nothing | 4937 |
| what is on its way (`sys.doomed`) | 4257 |
| ... only the positions in it | 4935 |
| mailboxes | 4316 |
| ... only their order | 4933 |
| whether a message is in the mailbox or still on its way | 2220 |
| mailboxes of finished processes; reference counters; what is left of dead processes; `gla_turn` and `gla_doze` | 4937 each |
| frames | 1641 |
| frames and messages | 153 |

So no bookkeeping makes states that differ in nothing: a canonical form
of it would merge none. The states are how far each process has come,
against what has arrived. About 75 % of the transitions there are of a
process that is the only one of its node that can run (`GlaAlone`), and
most of those took their turn with everybody else's because they sent to
another node, took a message or began a receive. In the scenarios with a
client beside a busy shard on every node (`group_restart_in_flight`,
`group_two_conflict`) most steps are of processes that are not alone.

### The rule

With `GlaAlone(p)` these go before all other steps too: the taking of
the oldest message (an idle GenServer) or of the first that fits (a
receive), the start of any receive, a send or cast to another node over
a link that is there, and, with three nodes, `Node.list/0` and
`monitor_nodes`. The message is on its way from then on and arrives at
any moment. The argument is in GlaKernel.tla above `GlaSettles`.

Two things do not commute with it, both found by generated programs
when the rule had no guard, and both kept as small tests:

- a link that goes. Sent before the cut a message can be lost; sent
  after it, it makes the link again;
- what waits until nothing is on its way between nodes: a timer that is
  due, a `:pg` scope or a registry that hears of a death.

No send goes first where such a timer or death is there already. Where
the link goes, or the timer or death comes, with a message on its way,
`GlaFarOk` fails and the check is done again without these steps
(`stats.node_steps_far`), the rest of the option as it was.

A third case came from thinking and not from the generator: a message
for a process that ends leaves with the burial, and nothing in the state
says any more that it was sent before a cut (`dead_cut`). Those senders
are noted in `gla_far.look`.

The first form noted every process that had sent first. The notes alone
took `group_two_conflict` from 149 010 to 184 949 states; the form here
looks at the step and the state instead. `Node.list/0` goes first with
three nodes only for the same reason (two nodes: 174 170 with it,
150 417 without).

### Savings

Steps together in both, the kernel of step 126 and this one one after
the other, 4 workers, on a machine with other work (load 9 to 32).

| scenario | distinct | | generated | time |
|---|---|---|---|---|
| `restart_settled` | 6 599 → 6 202 | 1.06x | 14 243 → 10 831 | 17 → 16 s |
| `three_found` | 4 937 → 2 561 | 1.93x | 9 642 → 3 734 | 15 → 14 s |
| `three_leave` | 13 010 → 8 630 | 1.51x | 25 131 → 13 091 | 23 → 19 s |
| `three_join` | 8 879 → 5 501 | 1.61x | 17 256 → 8 282 | 18 → 17 s |
| `three_withdrawn` | 17 113 → 11 272 | 1.52x | 42 509 → 20 906 | 28 → 24 s |
| `three_line_join` | 13 651 → 7 313 | 1.87x | 28 511 → 10 821 | 27 → 18 s |
| `three_line_conflict` | 49 870 → 25 656 | 1.94x | 157 335 → 54 778 | 61 → 36 s |
| `three_apart_conflict` | 277 732 → 145 951 | 1.90x | 740 814 → 280 696 | 280 → 140 s |
| `three_cut` | 156 380 → 81 329 | 1.92x | 327 006 → 118 901 | 142 → 85 s |
| `two_conflict` | 149 020 → 150 417 | 0.99x | 596 023 → 581 155 | 162 → 142 s |
| `two_death` | 2 969 → 2 735 | 1.09x | 5 835 → 4 424 | 11 → 11 s |
| `restart_mutant_any_generation` | 778 438 → 709 171 | 1.10x | 2 335 198 → 1 522 372 | 649 → 670 s |
| `restart_in_flight` | 730 448 → 650 578 | 1.12x | 2 215 241 → 1 407 659 | 735 → 769 s |

With three nodes and one busy process on each the rule saves a third to
a half of the states, and on the large ones 1.7 to 2 times the time. The
small ones are mostly the start of TLC. With a client beside a busy
shard on two nodes it saves a tenth of the states and no time: for
`restart_mutant_any_generation` and `restart_in_flight` the second run
had the higher load, and an earlier pair of `in_flight` (979 and 685 s)
had it the other way round, so neither says anything of the time.

Left out, as they saved no states: timers of dead processes that leave
with the burial, a begun receive beside a process that can run.

### What falls back

Of the 187 checks of the node tests (default tags) that are taken
together, 13 fail `GlaFarOk`: five of step 107 (`dist_laws_*`), one of
step 124, two of step 126, five of step 96 (`three_nodes_hermit_*`,
`three_nodes_news_*`). None of Group's, `three_cut` and `in_flight` with
their cuts included. The first attempt gives up after 15 to 171 states
and costs one start of TLC (2 to 4 s; twelve of them: 38 s with the old
kernel, 36 + 42 s now).

### Seen

Apart against together, this kernel: steps 0, 83, 88 to 92, 94 (both),
96 to 99, 101 to 105, 107 to 111, 116, 117, 119, 120 and 122 to 126 with
`GLA_NODE_STEPS=0` and `=1`: 404 checks with the same name in both, every
one with the same verdict, property and ends of runs. 182 of them were
taken together, 87 of these with more than one end; the others run apart
both ways and say nothing about the rule. (Tests that compare the two
settings themselves fail when one is forced; without it steps 91, 94,
105, 108, 110, 119 and 123 pass.)

Generated programs (`GlaPlus.Fuzz.Race`: three processes on two or three
nodes and a server; seed 31, six flavours): 174, all with the same
verdict and ends, 112 with more than one end. 35 were done again for
`GlaFarOk`, 1 for another reason. With the rule without a guard 2 of the
first 8 lost ends. Together the 174 have 513 000 distinct states for
587 000 apart: most of these programs cut links or have timers.

The kernel of step 126 against this one, steps together: the 13
scenarios of the table above and 12 of those that fall back, the same
ends and the same law broken in each.

The slow scenarios of the table with the steps apart, against this
kernel with them together: the same ends (`three_join` 52 202 distinct,
`three_leave` 57 467, `three_line_conflict` 102 806, `three_cut` 390 557,
`three_apart_conflict` 607 336, `two_conflict` 155 631 with three ends,
`restart_in_flight` 770 610), and the same law broken by
`restart_mutant_any_generation` (815 032). But for `two_conflict` each
has one end.

All numbers above are of the kernel before step 128. On the kernel with step
128: `three_found` 2 561 and `three_line_conflict` 25 656 distinct as
above (4 937 and 49 870 without the rule), `works_together` of step 126
falls back and has its 243 states and five ends; steps 124, 126 and 128
with `GLA_NODE_STEPS=0` and `=1`: 131 checks, the same verdict, property
and ends in each, 82 with more than one end; 28 were taken together, 22
of these with more than one end.

### The control

Copies of the kernel with one condition taken out; each loses an end
that the test names: `GlaFarOk` always true (three programs: a cut, the
number of nodes seen, a timer of no time; in two of them the verdict
turns into a pass), no `~GlaSettles` at the send, no note for a message
that leaves with a burial, no `GlaAlone`. The first form of the control
for the cut was no control: its program had the lost end also by another
run. It says now how many nodes are linked at the end.

`GlaCuts` (the code has a call that cuts a link) only says whether
anybody is noted. Where it is FALSE any link that goes makes `GlaFarOk`
fail. Links leave `sys.conn` in `Disconnect` and `NodeDown` only; a node
that stops is in `GlaNodeStepsOk` before that, and with that conjunct
taken out `GlaFarOk` finds it (test).

### Argued only

- That the rule keeps every end of a run: the argument, and not a proof.
  Most of Group's scenarios have one end, so equal ends say little there;
  the generated programs and the small ones have more.
- A mailbox that runs over because its owner is slow: such a run
  (inconclusive) may not be visited any more.
- A signal to a name has another carrier in `sys.doomed` when it is sent
  earlier; the order it stands for is the same.

### Found, not changed

- About 70 % of the states left have one step that goes first. To take
  rows of such steps in one transition would save most of these states,
  and the steps would be missing from a counterexample's trace.

### With step 128, and a monitor that is on its way

`"linkreq"`, `"unlinkreq"`, the `"farexit"` of a link and `"exit"` are
entries of `sys.doomed` now, and `GlaFarOk` counts messages only. The
rule needs nothing for them: a run with a link fails `GlaNodeLinksOk` in
the state after `link/1` (the caller has its half in that step), one with
`Process.exit/2` fails `GlaNodeStepsOk` in the state after the call, and
neither call goes first. Such a check is done with the steps apart.

If every monitor of a pid of another node becomes a signal that is
looked up on arrival, as that of a name and of a pid that is gone are:
the rule needs nothing for that either. The request has its place in the
sender's line and in `before` like a message, `monitor` never goes
first, a burial leaves it, and the next position is one more than the
highest (`PosIn`), so one that a burial took out leaves no two alike.
Its arrival writes `sys.mons`, which no step that goes first reads.
Argued; to be compared again when it is there.

## Step 128: links between nodes with a half at each end, `Process.exit/2` to another node, a node that stops with `async_signals`

Three refusals are lifted: a link between processes of two nodes with
`async_signals: true`; `Process.exit/2` to a process of another node, in
both modes; a node that stops with `async_signals: true`. The first one
protected more than step 122 said: what a link between two nodes is had
to change. Then the same was done for the default mode, which missed
runs that real nodes have. Stop requests to another node
(`GenServer.stop`, `:sys.terminate`) are still refused.

### What each refusal protected

Read at `OTP-28.5.0.1` (`bif.c`, `erl_proc_sig_queue.c`, `dist.c`,
`erl_process.c` of `erts/emulator/beam/`).

**The link.** The reason step 122 gave (the exit signal would not be
lost with the connection) is gone since step 124. But the model's link
is one thing, `{p, q}` in `sys.links`, that both ends have and lose at
once. On the BEAM each end has its own half and the other end is told:

| on the BEAM | what one link for both ends misses |
|---|---|
| `link/1` makes the caller's half and sends `LINK` (`bif.c:249` on); the other end has its half when it handles that (`erl_proc_sig_queue.c`, `OP_LINK`) | the connection ends first: only the caller is told `noconnection`. The other process ends first: the answer is `noproc` (`dist.c:2221`; from the queue of a process that is exiting, `erts_proc_sig_handle_exit`), not its reason |
| `unlink/1` marks the caller's half and sends `UNLINK_ID` (`bif.c:1292` on) | the connection ends first: the other end has its half still and is told `noconnection` |
| an exit signal that arrives is for the half that is there then: none, or one that is being unlinked, and it is dropped (`handle_exit_signal`, line 4677 on). It names the two processes and no link | `unlink`, `link`, and then the exit signal of the first link arrives: it ends the second |
| a half is marked until the acknowledgement with its id is back; a `LINK` that comes in meanwhile is dropped | both ends link, one unlinks: without this one end would have a half and the other none |
| a connection that ends leaves the halves and sends each a `noconnection` with the number of the connection (`dist.c:339`, scheduled, not at once: `schedule_con_monitor_link_seq_cleanup`); `unlink/1` before it is handled drops it, `link/1` before that does nothing | `Node.disconnect`, then `unlink`: told nothing |

Of the points asked about: `spawn_link` is local only, as before (a
started process is on its creator's node). `trap_exit` is asked when the
signal arrives (`Reap` did that already). The reason `:normal` of a link
is sent, and ignored on arrival by a process that does not trap exits. A
link's `:kill` can be trapped and stays `:kill`; only `exit/2` has the
untrappable one, which becomes `:killed` (`handle_exit_signal`: both
tests ask for `ERTS_SIG_Q_OP_EXIT`).

**`Process.exit/2`.** It protected the burial and the lost signal: the
kernel's `"exit"` entry was waited for by `Bury` and not lost with the
link between the nodes. Neither is hard since step 126.

**The node stop.** Without the option every death on the node has been
told when the node stops (`Calm`). With it a process can have ended with
its news not sent, and a monitor request, a fired timer or a local exit
signal can be on its way. `NodeDown` already took all of these by the
node of their processes, dead ones too. Only the halves of links were to
be added.

### The rules

`priv/tla/GlaKernel.tla`. One new field, `sys.flk`: the halves,
`<<p, q>>` for p's half of its link with q. `sys.links` has the links
inside a node. Nothing new is read from the generated module. (In the
first commit this was so only with `async_signals`; the last one has
made it so without the option too.)

- **`link(q)`** by p: p has its half at once and a `"linkreq"` goes in
  p's line to q. With a half there: nothing. Where no link between the
  nodes can be made (`Apart`): the half, and `noconnection` on its way.
  It waits for nothing (a link inside a node waits for p's signals to q).
- **The request arrives** (`ReapLink`): q has its half, unless it has
  one; with q gone, `noproc` is a `"farexit"` in q's line to p, so
  behind all that q has sent.
- **`unlink(q)`** by p: p's half goes at once, and an `"unlinkreq"` goes
  to q, whose half goes when it arrives. With a `noconnection` on its
  way to p for that half: both go, and nothing is sent.
- **An exit signal of a link** (`"farexit"`, `Reap`) counts only where
  there is a half, and takes it.
- **`Bury(p)`** sends one for each half of p whose connection is there.
- **`Disconnect`, `NodeDown`**: requests and exit signals on their way
  are lost (`WireOnly`), and every half gets one `noconnection`
  (`HalfLost`), which the half waits for.
- **The acknowledgement** of `unlink/1` is no entry. Until p has it, p
  drops a `"linkreq"` of q. In the model p drops one while p's own
  `"unlinkreq"` is on its way (`Unlinking`), and when that arrives, the
  requests of q that are on their way to p are marked (`LinkVoid`): they
  are the ones ahead of the acknowledgement. One that is marked and
  finds p gone is still answered with `noproc`.
- **`exit(q, reason)`** to another node is an `"exit"` entry in the
  sender's line, in both modes. It is one of the things a process sends
  (`Sent`), so it has its place against messages to names of that node
  too. The burial does not wait for it (`OnWire`), and the link that
  goes takes it. `Reap` did the rest already.
- `:global`'s kill of the process that loses a name used `"exit"` too
  and is to be waited for as before. It is a kind of its own now,
  `"gnexit"`.

**Without `async_signals`** the rules are the same. What was needed
besides dropping the test for the option:

- The burial of a process does not wait for a `"linkreq"` or an
  `"unlinkreq"` (`OnWire`), and does not drop those on their way to the
  process that ended (`ForNobody`): a request to link is to be answered
  with `noproc`.
- The `noconnection` of a half is on its way, where it was an exit signal
  that took effect at once and held everybody back (`Calm`). So others
  of the node can run before it is in.
- A monitor of a process of another node waits for what its caller has
  on its way there, but not any more for what `link/1` and `unlink/1`
  told (`Apply`; in both modes). Else `link`, `monitor`,
  `Node.disconnect` would always let the link arrive.

Signals inside a node take effect when they are sent, as before.

### Seen on real nodes

Fixture `test/fixtures/links_between_nodes.ex`, the same functions in
the model and on `:peer` nodes: three runs each in
`test/step128_links_between_nodes_test.exs`, and 20 runs each outside it
(OTP 28.5.0.1, one machine, other checks running). The outcomes of the
model are the same with and without `async_signals`. "Large": 64 MB
ahead on the connection; the sender has `async_dist` set, or `link/1`
and `unlink/1` wait for room and nothing is behind it.

| program | the model | 20 runs on real nodes |
|---|---|---|
| `unlinks_late` / `tells`: the worker is gone, alice unlinks when told | the `EXIT` was there; none | 20 none |
| `unlinks_after` / `tells`: she has taken the `EXIT`, then unlinks | the reason | 20 |
| `unlinks_first` / `hears_end`: she unlinks, then the worker ends | none | 20 |
| `unlinks_cuts` / `hears`: large, `unlink`, the link goes; what is bob told? | nothing; **`noconnection`** | 20 `noconnection` |
| `links_cuts` / `hears`: large, `link`, the link goes; what is bob told? | `noconnection`; **nothing** | 20 nothing |
| `links_watches_cuts` / `hears`: the same with a monitor after `link` | `noconnection`; **nothing** | 20 nothing |
| `cut_unlinks` / `hears`: the link goes, `unlink`; what is alice told? | `noconnection`; **nothing** | 19 `noconnection`, 1 nothing |
| `cut_links` / `hears`: the link goes, `link` | `noconnection` once | 20 |
| `has_crowd` / `cuts_and_tells`: the link goes, and one process tells another of its node, which is linked to the other node (one more has 200000 links there): what is first? | `noconnection`; **the message** | 6 `noconnection`, 14 the message |
| `apart_links`: no link can be made, `link` | `noconnection` | 20 |
| `apart_unlinks`: ... `link`, `unlink` | `noconnection`; **nothing** | 20 nothing |
| `links_late` / `ends_it`: large, `link`, the worker ends | `noproc`; the reason | 20 `noproc` |
| `links_dead`, `helper_dead`: a worker that is gone | `noproc` | 20, 20 |
| `relinks`, three nodes: the `EXIT` behind a large message, `unlink`, `link` | `noproc` with and without the first `EXIT`; **the reason of the first link** | 20 the reason, and no `EXIT` before |
| `helper_both` / `links_too`: both link, one unlinks and ends | none; `noproc`; the reason | 20 `noproc` (in 5 earlier runs once none) |
| `helper_again` / `unlinks_too`: both link, both unlink, one links again and ends | none; the reason | 20 the reason |
| `traps_late`: `trap_exit` set while the signal is on its way | ended; a message | 20 a message |
| `linked_to_it`, `trapping` / `ends_with_kill`: a link's `:kill` | `:kill` | 20, 20 |
| `stops_linked` / `two_workers` | `noconnection` | 20 |
| `stops_told` / `tells_waits`: the worker is gone, alice stops the node | the reason; `noconnection` | 3 the reason, 17 `noconnection` |
| `stops_kills` / `watched_worker` | `:shutdown`; `noconnection` | 20 `:shutdown` |
| `exits_between` / `takes_three`: a message, `exit/2`, a message | in this order | 20 |
| `exits_then_name_asks` / `has_box`: `exit/2`, then a message to the name | ended by the signal | 20 |
| `helper_exits` / `hears_both`: `exit/2` is the last act | the `EXIT`, then the `DOWN` | 20 |
| `exits` with `:kill`, `:normal`, `:shutdown` (four programs) | one outcome each | 20 each |
| `kills_linked`: `link`, `exit(pid, :kill)` | both `:killed` | 20 |
| `exits_cuts` / `stops_after`: large, `exit/2`, the link goes | ended; lives | 20 lives |
| `exits_apart`: no link can be made | lives | 20 |
| `exits_dead` / `dead_pongs`: the process is gone | nothing | 20 |
| `exits_late`, three nodes: `exit/2` arrives after a `DOWN` of another process | there; later | 20 later |
| `works_exits` / `works_until` (uses of a table around `exit/2`) | `:shutdown`; `{:shutdown, 2}` | 20 `{:shutdown, 2}` |
| `works_linked` / `ends_when_told` (... around `link`) | `:shutdown`; `{:shutdown, 3}` | 20 `{:shutdown, 3}` |

In bold: what the default mode did not have before this step. Each is
shown by the nodes.

### Controls

Three kernels: the one of before (`060fdac`), the one of the third commit
(`2a538a8`: halves with `async_signals` only, `exit/2`, the node stop)
and the one with halves in both modes (`b77e7a0`). Compared by scenario
name: the verdict, the property, a hash of the ends, and the number of
states.

**This step's tests with the kernel of before:** all 22 fail. Most
stop as unsupported; five fail in the default mode for an outcome that
is missing (in bold in the table above). The one about an alias fails
because the signal was let through (found, below). With the kernel of
the third commit 7 of 22 fail: those five, the one with no link between
the nodes, and the one that asks for `GlaNodeLinksOk`.

**The third commit against the one before**, steps 96, 99, 110, 122, 124
and 126: 122 names with the same verdict, ends and state counts, one
that was unsupported (a link with `async_signals`, step 122's refusal).
One more refusal has another text (step 96, the stop request).

**Halves in both modes against the kernel of before**, the same files
and 29 other steps' (0 60 67 74 83 84 88-92 94 97 98 101-105 107-109 111
116 117 119 120 123 125; slow ones excluded as in the suite). A check
without a link between two nodes has the same ends and the same counts.
Two kinds of checks cannot be compared so, and differ in the same way
between two runs with the kernel of before: four checks of step 92 that
stop at a counterexample (`highlander_kill_named`: 8719 and 9022 states,
and 8589 now; the same verdict and property), and the generated programs
of step 60, which have no fixed names and whose set is not the same in
every run (they are compared with the BEAM, and pass). What has changed,
all with a link between nodes:

| check | distinct states | ends |
|---|---|---|
| `three_nodes_cut` (step 96) | 614 -> 1800 (2.9x) | **a deadlock is new**, see below |
| `down_on_way_unlinks` (124) | 155 -> 251 (1.6x) | the same |
| `three_nodes_cut_plain` (96) | 142 -> 184 (1.3x) | the same |
| `node_steps_ended` (105) | 206 -> 258 (1.25x) | the same |
| `node_restart_watch`, `_never_again` (99), `down_on_way_helper_stays`, `_links_again`, `_link_cuts`, `_link_told` (124), `down_transit_link_ends_cuts` (122) | 1.11x to 1.15x | the same |
| `three_nodes_link_dead`, `_apart` (96), `down_on_way_helper_cuts` (124), `last_message_links_gone` (126) | 1.02x to 1.09x | the same |

`three_nodes_cut` links to a process of c, disconnects c at once, and
that process waits for its `:noconnection`. When the link between the
nodes goes before it has heard of the link it is told nothing and waits
for ever. That is `links_cuts` of this step, where real nodes showed it
in 20 of 20 runs; in step 96's own program, with nothing ahead on the
connection, real nodes have not shown it. The program now waits until the
other end has heard of the link.

This step's own programs have 1.05x to 4.7x the distinct states of the
default mode before. Over 1.5x: `has_crowd` 4.7, `links_cuts` 2.8,
`helper_again` 2.8, `cut_links` 2.3, `helper_both` 2.3, `cut_unlinks`
2.2, `unlinks_late` 1.6, `relinks` 1.6, `unlinks_cuts` 1.55. So it is
the checks in which links between nodes are made or taken away while
something else happens that grow; the largest has 957 states.

**`GLA_NODE_STEPS=0` and `=1`** over this step's tests: 22 pass with
each, and the 87 names have the same verdict, property, ends and counts.
Three stay together (`exits_alias`, `exits_apart`, `exits_dead`: no
signal is on its way in them); the others with the steps together are
done again apart. The files of steps 96, 99, 122, 124 and 126 pass with
`=1` too, with the same verdicts and ends as without it.

### `node_steps: :together`

With `async_signals` the steps are apart. Without it two things are new:

- The `"exit"` entry between nodes, which can end a process of p's node
  between two uses of a table. `GlaAlone` and `GlaNodeStepsOk` name that
  kind already, only a call of the kernel that never goes first makes
  it, and the state it is in fails the invariant.
- A link between two nodes is in `sys.flk` now, and `GlaNodeStepsOk`
  looks for it in `sys.links`. So there is an invariant beside it,
  `GlaNodeLinksOk`: `sys.flk = {}`. `link/1` gives the caller its half in
  the step of the call, so a run with such a link fails it from that step
  on, as it failed the other one before.

Such a check is done again with the steps apart (seen: `works_exits` /
`works_until` and `works_linked` / `ends_when_told`, the same two ends
each). `"gnexit"` needs no mention in the comment above `GlaAlone`: a run
that has it has had a `:global` name, which fails the invariant.

### Argued only

- That the model has no run the BEAM has not: from reading the source,
  and from the nodes' outcomes being among the model's. The nodes do not
  show every outcome the model has (the table).
- That the acknowledgement needs no entry (above).
- The order "`noconnection` of the old connection, then what comes over
  the new one": a new connection waits until the old one's halves have
  been told (`dist.c:5208`, `pending_nodedown`).
- `async_signals` has no counterpart to switch on.

### Found, not changed

- (Changed by step 129.) A monitor of a process of another node that is there is made only when
  the messages its caller has sent to that process have arrived (`Apply`,
  with and without `async_signals`). So `send`, `monitor`, and then
  `Node.disconnect` by one process never loses the message in the model.
  On the BEAM it can. (A monitor of a name, or of a process that is gone,
  does not wait since steps 119 and 120; a call does not either.)
- A link inside a node takes effect at both ends at once with
  `async_signals` too. On the BEAM it is a signal there as well.
  Fixed in step 148.
- An exit signal that has come in and was not handled when the
  connection ended keeps its reason on the BEAM. In the model it has
  arrived (an `EXIT` message, or an end) or is lost. The two differ only
  for a process that then unlinks and links again.
- A process that really ends with the reason `:noconnection` is taken
  for a connection that ended (step 126 has the same): `unlink/1` then
  drops its exit signal for a link made again too. Fixed in step 148.
- Stop requests between nodes: `proc_lib:stop/3` starts a helper that
  monitors the server and asks with a `:system` message. The model's
  request is an entry of the mailbox made at once; it would have to be a
  signal on its way with an answer on its way back. Not looked into
  further.
- `Process.exit/2` to an alias of a process of another node was not
  refused before: the signal went to the process as one inside a node
  (seen with the kernel of before). It is refused now.

## Step 129: a monitor of a process of another node is on its way

A monitor of a name of another node is a signal on its way since step
119, and one of a pid whose process is gone since step 120. One of a
process that is there was not: without `async_signals` it was there at
once, and in both modes the step waited until what its caller had sent to
that process had arrived. So `send`, `monitor`, `Node.disconnect` by one
process never lost the message, and a process that ended after the
monitor was asked for never gave `:noproc`. Real nodes show both.

### Seen on real nodes

Fixture `test/fixtures/monitor_on_its_way.ex`, 20 runs each (OTP
28.5.0.1, one machine, other checks running), and three in
`test/step129_monitor_on_its_way_test.exs` (all but
`works_watches`). "Large": 64 MB ahead on the
connection, the sender with `async_dist`. The outcomes are alice's and
the one of the other process; before: kernel `2e98284`, with
`async_signals` the same where nothing is said. Now both modes have the
same outcomes.

| program | before | now | real nodes |
|---|---|---|---|
| `sends_watches_cuts`: large, `send`, `monitor`, the link goes | the message arrives | and **it is lost** | 20 lost |
| `casts_watches_cuts`: the same with a cast | arrives | and **lost** | 7 lost, 13 arrived |
| `watches_late`, three nodes: large, `monitor`, then the process is ended through the third node | its reason (with the option `:noproc` too) | and **`:noproc`** | 20 `:noproc` |
| `requests_late`: the same with `:gen_server.send_request` | the reply; the reason (with the option `:noproc` too) | and **`:noproc`** | 20 `:noproc` |
| `calls_late`: the same with `GenServer.call` | the reply; the reason; `:noproc` | the same | 20 `:noproc` |
| `watches_stops`: large, `monitor`, then the message that ends the process | the reason | the same | 20 |
| `stops_watches`: large, that message, then `monitor` | the reason; `:noproc` | the same | 20 the reason |
| `unwatches_cuts`: large, `monitor`, `demonitor`, the link goes | `true`, nothing | the same | 20 |
| `cut_unwatches`: large, `monitor`, the link goes, `demonitor` | `true`; `false`; no message | the same | 20 `false` |
| `calls_cut`: a call while another process takes the link away | the reply; `:nodedown` with the request handled, or not | the same | 20 the reply |
| `works_watches`: uses of a table around `monitor` | the reason; `:noproc` | the same | 20 the reason |
| `notes_watches`, three nodes: large, a message to carol, `monitor` of carol's worker, which is told to end; after its `DOWN` news goes to carol through bob | the message first; the news first | **only the message first** | 20 the message |
| `large_watches`: the same, and the message is the large one | the large one first; the news first | **only the large one first** | 20 the large one |
| `watches_notes`, three nodes: large, `monitor` of carol's worker, a message to carol, who ends the worker | the reason (with the option `:noproc` too) | **only the reason** | 20 the reason |

In bold: what changed. In the last three programs outcomes went away:
see "Order" below. `GenServer.call` has no outcome that was
missing: nobody can tell that a caller is in its call already, so a
server that ends after the call began looks like one that ended before.

### The rule

No new mechanism: a monitor of any pid of another node (`FarPid`; before
`FarGone`, only where the process is gone) is the entry of seven elements
of step 120, in both modes. `async_signals` had its own way for a process
that is there (an entry of five elements, and the monitor in `sys.mons`
from the start); that is for monitors inside a node only now. The entry
of step 120 was taken because it keeps its place among all its sender's
signals to the node. With the other one a `:noproc` could be there while
an earlier message of the caller to a third process of that node was
still on its way.

- **`sys.mons`** has the monitor when the request has arrived
  (`ReapNamed`), and not before.
- **The process ends first**: the entry stays (`ForNobody`), and gives
  `:noproc` when it arrives, in line behind what that process sent.
  `Bury` tells the monitors that are in `sys.mons`.
- **`Disconnect`, `NodeDown`**: a request on its way, or its `:noproc`,
  becomes `:noconnection` (`gla_pend`, `gla_back`), with nothing changed.
- **`demonitor`** takes the request off its way (`DropMon`); `:info` says
  `true` for it. As for a name.
- **Calls** (`FarCall`) make their monitor by the same operation: the
  request of the monitor and the message are two signals in one line, by
  pid as by name. This goes for a `:global` name too, which is a pid for
  the caller.
- **Order.** The entry keeps its place among all its sender's signals to
  that node, whoever they are for, as one to a name does (step 119: one
  connection, one line). That takes outcomes away, the only place where
  this step does: a `DOWN` can not be there before a message that was
  sent to a third process of the node ahead of the monitor, and a message
  sent after the monitor can not end the process before the request is
  there. The nodes never showed those, also where the message ahead is
  64 MB and goes in pieces (the last three programs above). Two messages
  by pid to two processes still have no order.

### `node_steps: :together`

The argument above `GlaAlone` holds. It has this kind of entry since step
123: making it is the end of a step, and `ReapNamed` reads who is alive
and writes `sys.mons` and `sys.doomed`, which nothing inside a step reads.
Before, the monitor of a process that is there wrote `sys.mons` at the
end of a step; now `ReapNamed` does. A call to another node fails
`GlaNodeStepsOk` as before.

### Controls

The old kernel is `2e98284`, taken by commit. One TLC at a time; tests
with the tag `slow` are left out, as in every ordinary run.

**The new tests on the old kernel**: 4 of 8 fail, those of the lost
message, of `:noproc`, of the request and the call (`requests_late`), and
of the order with other processes. The other four (the order to one
process, `demonitor`, a call under a cut, `node_steps`) hold what was
right before and has to stay.

**Old against new** on the files of steps 90, 92, 94, 96 to 99, 101, 102,
105, 107, 110, 117, 119, 120, 122 to 126 and 128: all tests pass with
both. Of 409 checks with the same name in both (the names of the random
programs of `step94_translation_fixes_test.exs` change from run to run
and are not among them), **no verdict and no set of ends changed**. A
check that stops at its first counterexample has only its verdict to
compare. 94 have another number of states, distinct or generated; all
together the distinct ones go from 925,659 to 983,562 (6 % more). Group's
43 checks have the same counts.

Distinct states, those that grew by a fifth or more:

| check | old | new | new / old |
|---|---|---|---|
| `highlander_stop_named` | 4040 | 7730 | 1.91 |
| `three_nodes_odd_stop_request` | 9 | 16 | 1.78 |
| `highlander_stop` | 1552 | 2722 | 1.75 |
| `highlander_kill_child` | 235 | 393 | 1.67 |
| `highlander_connected_ask` | 88406 | 136674 | 1.55 |
| `three_nodes_cut` | 1426 | 2080 | 1.46 |
| `links_links_watches_cuts_hears` | 272 | 380 | 1.40 |
| `links_links_watches_cuts_hears_async` | 274 | 380 | 1.39 |
| `highlander_kill_named` | 9734 | 13027 | 1.34 |
| `node_steps_110_linked_together` | 168 | 212 | 1.26 |
| `node_steps_110_linked_apart` | 168 | 212 | 1.26 |
| `dist_laws_dir_table` | 23 | 29 | 1.26 |
| `dist_laws_dir_state` | 23 | 29 | 1.26 |
| `highlander_connected` | 236 | 292 | 1.24 |
| `remote_call_at_most_once` | 180 | 222 | 1.23 |
| `example_retry` | 180 | 222 | 1.23 |
| `three_nodes_cut_plain` | 184 | 226 | 1.23 |

The largest growth on Highlander and on three nodes is 1.91 and 1.78, so
calls were not left out. Highlander's checks that stop at a
counterexample (`kill_named`, `part_named`, `part_two`, `solo_kill_two`)
vary a little between runs of one kernel.

Less than a fifth more:
`remote_call_three_nodes` 724 to 862, `example_retry_with_id` 207 to 245,
`remote_call_door_insists` 219 to 257, `down_on_way_works_together` 167 to
195, `down_transit_stays` 77 to 89, `down_transit_assumes` 77 to 89,
`links_helper_again_unlinks_too` 587 to 673, `down_transit_sync_ends_cuts`
88 to 100, `down_on_way_cuts` 88 to 100, `down_transit_late` 90 to 102,
`down_on_way_works_apart` 190 to 214, `links_helper_exits_hears_both` 100
to 112, `down_on_way_told` 102 to 114, `last_message_unwatches_last` 956
to 1068, `last_message_works_together` 243 to 271,
`remote_call_asks_again` 158 to 176, `down_on_way_unwatches` 114 to 126,
`down_on_way_stops` 116 to 128, `node_steps_110_linked_watched_together`
118 to 130, `node_steps_110_linked_watched_apart` 118 to 130,
`down_on_way_three` 244 to 268, `down_on_way_last` 124 to 136,
`remote_call_twice` 106 to 116, `highlander_part_two` 246 to 268,
`last_message_unwatches_plain` 136 to 148, `last_message_unwatches_info`
136 to 148, `node_restart3_apart` 412 to 448, `last_message_works_apart`
276 to 300, `last_message_unwatches_flush_info` 138 to 150,
`links_stops_linked_two_workers` 279 to 303,
`down_transit_sync_backlog_cuts` 142 to 154, `remote_call_cast` 76 to 82,
`last_message_boxes_alice_0` 412 to 444, `last_message_box` 206 to 222,
`node_restart_watch` 136 to 146, `node_restart_never_again` 136 to 146,
`last_message_boxes_anna_0` 440 to 472, `remote_call_once` 139 to 149,
`remote_call_door_once` 139 to 149, `down_on_way_two` 572 to 608,
`remote_call_waits` 37 to 39, `remote_call_door` 40 to 42,
`remote_call_dials` 82 to 86, `remote_call_reply` 44 to 46,
`remote_call_global` 44 to 46, `remote_call_assumes` 44 to 46,
`last_message_bye` 48 to 50, `remote_call_noproc` 52 to 54,
`remote_call_late_reply` 53 to 55, `remote_call_halt` 110 to 114,
`down_transit_call` 60 to 62, `remote_call_gate` 62 to 64,
`remote_call_steps_together` 904 to 918, `remote_call_steps_apart` 904 to
918, `remote_call_race_caller_side` 904 to 918, `remote_call_soon` 194 to
196, `highlander_part` 7108 to 7180, `remote_call_reply_lost` 242 to 244,
`remote_call_race_server_side` 615 to 619.

Fewer, mostly with `async_signals`, which had two entries for a monitor
(`sys.mons` and the signal) and lets less happen in between now:
`highlander_solo_kill_two` 188 to 180, `links_helper_both_links_too` 957
to 888, `links_stops_linked_two_workers_async` 359 to 303,
`links_helper_again_unlinks_too_async` 1259 to 901,
`links_helper_both_links_too_async` 1725 to 1162.

The same number of distinct states, or less than half a percent more,
with another number of generated ones:
`highlander_part_named` 77393 to 77460, `remote_call_async_reply_lost`
244, `remote_call_async_reply` 46, `remote_call_async_noproc` 54,
`links_helper_exits_hears_both_async` 130, `last_message_boxes_anna_1`
592, `last_message_boxes_alice_1` 556, `down_transit_stays_async` 99,
`down_transit_late_async` 122, `down_transit_cut_async` 110,
`down_transit_call_async` 158, `down_transit_backlog_async` 178,
`down_on_way_last_async` 152.

Also run, new kernel against the one of step 128: steps 81, 83, 88, 89,
91, 103, 104, 108, 109, 111, 113, 116 and 121. All pass, with the same
verdicts and ends; the largest growth there is 1.23.

**`node_steps`**: the files of steps 92, 96, 99, 105, 110, 117, 119, 120,
122, 124, 126 and 129 with `GLA_NODE_STEPS=1` against the runs without
it, where a check has its steps apart unless it asks for them together:
the same verdicts and ends in every check with the same name. Six tests
of steps 105 (4) and 110 (2) fail with the variable, the same six on the
old kernel: they compare the steps apart with the steps together, and the
variable makes both the second.

### Argued only, and not run

- A check on one node can not change: `FarPid` is false without nodes,
  and the exception in `Apply` that is gone was for `link` and `unlink`
  between nodes. The one-node files were not run again.
- `NodeDown` with the request of a living process on its way: the path of
  step 120, whose tests pass; no new program for it.
- The tests with the tag `slow`, and a kernel in which calls keep their
  old monitor, were not run.

## Step 130: a counterexample on several nodes, replayed on real ones

`mix gla.check --replay` refused every scenario with `nodes:`. Now it
writes a script for it, or says at which step and why there is none.

### How the script makes the order happen

- It starts one `:peer` node for each node of the scenario, without
  epmd, listening on 127.0.0.1. The cookie is drawn, and goes to the node
  over its standard input, not in its arguments.
- The nodes do not connect to each other but to ports of the script,
  which is a relay between them. It holds back a connection until the
  trace says that the nodes connect, and each packet until the step in
  which that signal arrives. What it holds when the link goes is lost.
- The relay passes the bytes of the nodes unchanged and in their order,
  with two exceptions. In the handshake it clears three flags of what a
  node says it can do (the atom cache, fragments, OTP 28's signals with a
  priority), so that a packet can be read. And behind each packet it lets
  through it adds a message of its own to the script's process on that
  node, which tells that the packet is in. No process of the program gets
  anything from it.
- Every program of the machine can connect to these ports. The relay
  decodes nothing before the node behind it has accepted the connection,
  which is after the check of the cookie; a frame or packet that is too
  long (512 MB), too early or unreadable ends that connection only.
- The scenario's modules are compiled with a stop before each call that
  others can notice, before each `receive`, and at both ends of a
  callback. One process runs at a time, from a stop to the next. A stop
  is a row of a table and no message, so the mailbox is the program's.
- Each step is compared with the real one: operation, line, message,
  reply, return value, the mailbox before a message is taken, who is
  dead and with what reason, which nodes are connected. At the end:
  results, server states and ends, `replay:` if there is one, and the law
  applied to a view made of what the nodes have. Only then
  `REPRODUCED`.

The lines of a trace do not say which signals are on their way. They are
in TLC's states, which `%GlaPlus.Check{}` now keeps (`states`, packed) for
a counterexample with `nodes:`. The kernel and the compiler are as they
were.

### What cannot be forced

In the model a signal can arrive at any moment. A node tells its own
processes at once that a connection has ended, and what one node sends
another arrives in the order in which it was sent. So the writer of the
script follows the trace with the real order beside it. A signal that
real nodes have earlier is harmless until somebody looks: where a
receive gives up, a server takes its next message, or a process goes on
that would have ended, the trace is refused. Where a `receive` takes
another message, it depends on its patterns; the script looks whether it
leaves the early one where it is, and ends with `COULD NOT REPLAY` if
not.

Refused always: stubs, a `gen_statem`, a node that stops or starts again,
timers, the time of a call, a receive that gives up after more than two
seconds, `:global`, `:pg`, `Registry`, `GenServer.stop`.

### Seen

Counterexamples of the tests of steps 81 to 128 and of `examples/`, one
run of each script (Elixir 1.20.5, OTP 28.5). Not every test of those
files was run. The table is from before step 129 (a monitor between nodes
is on its way) was merged here, and from states of the code a little
before the last. With both: the tests of
`test/step130_replay_nodes_test.exs`, `examples/single_holder`, and 14 of
the scripts of the table again (steps 110, 117, 119, 120, 123, 124, 128),
all reproduced. "As it is": the scenario's own program.

| from | reproduced as it is | refused, or not possible |
|---|---|---|
| `examples/`: split_brain, retry, keep_after_heal | 3 of 3 | |
| 81 | 2 | 1: `:pg` |
| 89, 91, 92 | 0 | 5: `:global` |
| 99, 103 | 0 | 4: a node stops |
| 105, 107, 110 | 29 | 5: a node stops; 2: a timer |
| 117 | 5 | 4: `gen_statem`; 1: the time of a call |
| 119, 120, 123 | 16 | |
| 121 | 5 | |
| 122, 124, 126, 128 | 3 | 5: an order the nodes do not have; 35: see below |
| 87, 90, 94, 97, 98, 101, 102, 104, 109, 111, 125 (Oban, Group) | 0 | all: stubs (by the rule, not run) |

60 of the 122 of steps 81 to 128. The 35: these fixtures ask whether they
run on real nodes and then send 64 MB first, to have the order by chance
often enough. The script says `COULD NOT REPLAY` at that line, rightly: it
is another program. With the branch the model has, on both sides, 33 of
the 35 are reproduced and 2 are not possible (the receive takes the
`DOWN` or `EXIT` that is there before the message).

Controls (`test/step130_replay_nodes_test.exs`): a changed reply in the
trace, a step taken out, a program without the fault (with the lines
where they were): `COULD NOT REPLAY`. Another end in the trace, a law
that is true: `NOT REPRODUCED`. Strangers at the ports of the relay
(unreadable packets, empty and endless frames) change nothing. A script that is ended with `TERM` exits
with 143 (the BEAM's own way is 0, which would have said REPRODUCED) and
one that is killed with 137; its nodes are gone within a second. After a
`KILL` a directory with one compiled module stays in the directory for
temporary files.

Seven scripts were also run once on OTP 27.3 (Elixir 1.19.4) and OTP 29.1
(1.21-rc): reproduced, but for the one on OTP 27 that has the modules of
`GlaPlus.Laws` in it, compiled for OTP 28. It says so.

### Found

With the kernel before step 129 one trace was refused for a reason that
was the model's: in `helper_both_links_too` (step 128) bob links to a
worker and then monitors it; the monitor was there when the worker
ended, and the link, sent before it, was not. One connection does not do
that. Step 129, made at the same time, has the monitor on its way behind
the link, and the trace it gives now is reproduced.

### Argued only

- That a trace is refused for a good reason: from the order of signals on
  one connection and from what a node does when one ends. The refused ones
  were not tried.
- That a script has the same result each time. There is one scheduler and
  one running process on each node, and the script waits until each
  packet is through. Up to now a script has been run once or a few times,
  not 20 times.

### Not done

- What is refused above. A node that stops is the largest part of it
  without stubs (the peer would have to be stopped and started by the
  script), then `:global`.
- A server of a library that has no debug information in its beam file
  cannot have the stops.
- A program that compares `node()` with a name of the scenario does
  something else on nodes with other names.

## Step 131: findings of two outside reviews of steps 127 to 130

Two findings of a review of the kernel. (1) With `node_steps:
:together`, a step that goes before all others must not be able to
repeat for ever, and two such steps could: a send to a pid of another
node whose process is gone (no message is made), and under `clock:
:quiet` a sleep of no time. A process that did either for ever went
first for ever, a message on its way to another process never arrived,
and a check passed exhaustively (24 states) where the steps apart find
the crash that message leads to (58 states). Both steps are now counted
like the other steps that can come back to a state, so after 16 in a row
one state is taken with all its steps; the argument for why a row of
first steps ends is written out in GlaKernel.tla at GlaFarSteps. The
cost was nil on the ten scenarios of step 127 that were compared and 2
states in 25 340 over 100 checks of the two- and three-node tests, with
the same verdicts and ends apart and together. What remains: a process
that sends to another node for ever goes first until the mailbox bound,
and the check is inconclusive where the steps apart may show another
process's crash first; it is never a pass. (2) The reply of `{:stop,
reason, reply, state}` to a caller on another node was lost when
`terminate/2` raised in a call of the kernel (a send to a name nobody
has, a call to a server that is gone). gen_server sends that reply
however `terminate/2` ends, unless the process is killed there, and so
does the model now; two real nodes on OTP 28 show the same six outcomes.
Tests: test/step131_kernel_review_test.exs, each fix with a copy of the
kernel as it was, on which the wrong answer comes back.

A review of the replay on real nodes (step 130). A counterexample now
says which property it is of (`violated` in the result: kind, index,
module, function and arguments of an Elixir law, the name of a check or
invariant), and the replay script calls that law, not the first one with
the same function name. For an invariant written in Elixir the model
prints whether the run has ended in the violating state, and the replay
gives the law that `finished` instead of reading it from the text of the
reason. The script's last line now says how much a run has shown:
REPRODUCED only where the property itself was asked of the nodes (an
Elixir law, Deadlock, NoCrash); OUTCOME MATCHED where the steps and the
end were the model's but the property is one the script does not ask
(checks by name, TLA+ invariants and properties, and one_outcome, which
needs two runs); a TRACE MATCHED line comes before either. Exit status
stays 0 for both, 1 for NOT REPRODUCED, 3 for COULD NOT REPLAY. With
`modules:` a trace step in code that the script does not instrument
(Task, gen, a dependency that is not named) is now refused when the
script is written, as it already was without `modules:`. The guide
"Distributed scenarios" has a table of what a successful replay shows
for each kind of property. Tests: test/step131_replay_review_test.exs.

Security: the nodes that GlaPlus.TwoNodes, GlaPlus.ThreeNodes and the
real-node tests start no longer have their cookie on the command line,
where other users of the machine could read it with ps. The cookie is
drawn at random once for the calling VM and given to each node, one that
is started again too, over its standard input; the nodes listen on
127.0.0.1 only, and an epmd that such a node starts does too (one that
already runs is left as it is, and by default listens on every
interface; it tells node names and ports, not cookies). Until its cookie
is set, a node has the default cookie of the user's ~/.erlang.cookie.
This also repairs the harness on OTP 27, where the previous change
called :persistent_term.put_new/2, which exists only from OTP 28.4. The
standalone reproductions under docs/upstream_repro that start nodes
(group, highlander, oban) used fixed cookies that are in the repository
and listened on every interface; they now draw a cookie for the run, set
it the same way and listen on 127.0.0.1 only.

Checked on Elixir 1.20.5 / OTP 28 by the test files named above and the
files of steps 105, 110, 113, 117, 120, 123, 126 to 130; the harness
test also on OTP 27. Not run on these changes when this was written: the
full suite on both version pairs, the slow suite, the tests of steps 90,
92, 94 and 104 with the new start of a node, anything on OTP 29. Not
taken from the reviews: `node_steps: :together` with `cover:` (a node
that stops and a cut link fall back to the steps apart anyway, so the
gain is unclear); a census date said to be in the future (it is not);
merging these notes into 0.1.0-beta.1 (that tag is published).

## Steps 132 to 137. Recovery, replay and histories

Step 132 compares the two node scheduling modes on loops, dead
recipients and disconnects. Step 133 checks effects by request id,
acknowledged writes and fencing tokens. Steps 134 and 135 replay node
stops, successive boots and direct calls to clock and timer stubs on
peers. Step 136 checks that accepted work finishes or changes hands
exactly once. Step 137 checks up to four completed operations against
a sequential reference, respecting the order of non-overlapping calls.

## Steps 138 to 141. Remote stops and calls

The model and peer replay follow remote stops and supervisor shutdown,
including calls from terminate/2. A stop can receive the system reply
and lose the connection before the exit arrives. Steps 140 and 141
follow :erpc workers and GenServer.multi_call requests. A worker can
still have effects after the caller times out.

## Steps 142 and 143. Three-node :global

Names are local by default. Shared names require a stable mesh with
`connect_all: true`. Locks can span all three nodes in either mode.
The first model waited for each answer before sending the next request.
OTP sends in list order and collects the answers afterwards. Step 143
lets both remote requests be outstanding at once. If a refusal arrives,
the caller rolls back grants it received. If the link drops first,
the caller can miss the refusal and keep a grant on the other node.

## Steps 144 and 145. Comparing schedules and repairs

`scripts/fuzz.sh --race 7` runs the seeded generators with steps apart
and together. The comparisons include verdicts, observed ends, coverage
and bounds. A shell setting of GLA_NODE_STEPS would override both
scenarios, so the script clears it for this comparison.

`Laws.repair_equivalent?/2` compares sets of observations for two
exhaustive passes. Include inputs in the observation so that outcomes
for different inputs cannot mask one another. Both paths could agree
on the same bad result. Check each separately with `no_resurrection/2`
for withdrawn versions and `monotonic_reads/1` for client histories.

## Step 146. A withdrawn Group registration

The `snapshot` and `long_journal` cases of step 125 run the same
operations. Only the journal capacity differs. Each check requires
the intended repair path and observes each replica's claims and owner
of "k". Each client registers once, so its node identifies the claim.

Both paths satisfy `no_resurrection/2`. Neither brings back b's
withdrawn claim. They fail `repair_equivalent?/2` because both replicas
keep a's claim after a snapshot and lose it after journal repair.
This is the loss of a live owner's registration from step 125.

The compiled property exposed a startup cost in TLC. While computing
the level of an invariant, TLC followed calls into the generated
property repeatedly. Passing the property as an operator parameter
through Via2 keeps that walk out of the generated code, as Via5
already does for Step.

## Step 147. Replaying locks and membership on peers

The script puts stops in private copies of OTP's global and gen_server
clients. The name servers on the peers run unchanged. At a remote lock
decision the script lets the request through and waits for the reply
on the connection. It can then deliver that reply or lose it when
the link is cut. It compares the answers by node before the caller
continues. OTP chooses whether to roll back and runs the transaction
callback. Local decisions can already have happened by the time the
model takes them. Retry delays and name registration are still outside
replay.

An OTP pg scope runs on its own. The script binds its pid to the
model's scope at start_link. At a peer update it waits for the scope
to show the groups and members of the trace. It checks the calls of
the clients separately, including the order of which_groups. Discovery
can happen too soon to observe an intermediate state. In that case
the script reports that it could not replay the trace.

## Step 148. Local link requests and the reason `:noconnection`

With `async_signals: true`, local `link/1` and `unlink/1` use the two
halves from step 128. The caller changes its half at once. The request
to the peer goes in the same queue as a later send. A peer can see the
caller register a name before it sees the new link, but a message sent
after registration reaches it after the request. A peer that exits
before installation can leave the caller with `:noproc`. As in OTP's
`link_opt`, a caller that does not trap exits gets an immediate error
for an already missing local pid. A child created by `spawn_link`
starts linked at both ends. Unlinking leaves the peer its half until
the request arrives. The default local model still updates both ends
together. The mailbox bound also limits pending requests and replies
so repeated links to a dead pid cannot queue `:noproc` indefinitely.

A process can exit with the atom `:noconnection` while the connection
is up. The kernel marks notifications generated by connection loss
with `cutdown` and `cutexit` until delivery. This lets `LastNews` order
real exits behind earlier sends to names, `CutHalf` discard only a
broken connection's notification on unlink, and replay wait for real
exit packets. Elixir code sees the same reason in both cases.

## Step 149. Delayed local lock decisions and peer discovery

A multi-site lock request can reach its second server before its first
server decides. Replay keeps the local send from OTP's multi_call in the
peer's gate table until gl_decide. The agent sends the original request,
including the caller pid and reply alias, and follows it with a system
request to the same name server. That puts the decision before the next
step. OTP still collects the replies and rolls back any partial grant.

A reply can be ahead of a competing request, a rollback or a message on
the connection. Replay pairs each gl_arrive with its gl_decide by caller
and connection. Only a paired reply can reach the paused caller early.
The later arrival step then has nothing left to deliver. A reply lost
on disconnect must stay on the connection.

For pg_sync, the queue that shrank in pgNet identifies the sending node.
Discovery can exchange empty snapshots freely. The script holds a
snapshot with members and subsequent updates until the receiving scope
needs them. If a later packet must reach a different process first, the
script pauses the scope and delivers the packets in order. Client reads
still see the scope's own ETS table. The scope resumes for a membership
update or a local write. OTP may then process several queued updates
before a read, so some intermediate states remain out of reach.

## Step 150. Less work per TLC step in the Group checks

On the two large Group checks, Java Flight Recorder put 23% and 22% of
TLC worker samples in Context.lookup. Tool.evalImpl and Tool.evalApplImpl
together accounted for 54% and 55%. To find the expressions behind
those calls, a separate run sampled every 1,999th operator application
through level 24. AtomRank, AtomBytes and BytesAtom accounted for 38%
of samples in the conflict and 36% in the restart. Each lookup walked
a CASE in the generated code, comparing the argument over and over.

TLC now evaluates two constant functions for the program's atoms. One
maps a name to its rank, bytes and printed form. The other maps bytes
back to the name. The domain checks keep the errors for unknown atoms.
MapPutRaw uses TLC's function override with the new entry on the left,
so it needn't evaluate a conditional for every key.

Calm looks for pending deaths across all processes. The ordinary actions
of a live process share that test in both exhaustive and random search.
Bury and NodeUp remain independent of Calm.

The same generated Group programs ran one at a time with TLC 1.7.4,
one worker and no graph dump or profiler. The times include JVM startup.
Both runs of each program generated the same counts and reached the
level limit without an error. These are bounded searches.

| Group check | Level limit | Generated | Distinct | Before | After |
| --- | ---: | ---: | ---: | ---: | ---: |
| `two_conflict` | 45 | 28,859 | 7,773 | 84.0 s | 49.6 s |
| `restart_in_flight` | 55 | 18,379 | 5,404 | 72.9 s | 40.0 s |

At level 24 the operator samples fell from 75,318 to 34,512 for the
conflict and from 36,950 to 14,997 for the restart. Step still took
about a fifth of those samples. A trial dispatching groups of 64
program counters took 46.9 and 39.4 seconds at the longer limits.
The small difference in a single trial didn't warrant keeping a
second level of dispatch.

## Step 151. Overlapping partitions and name exchange on three nodes

With `connect_all: true`, losing a-b starts two reports. The one
from a travels over a-c and asks c to remove b. The other goes over
b-c and asks c to remove a. As in global.erl, receiving a report
and removing the connection are separate steps. Losing the carrier
can drop the other report. A requested disconnect produces no new
report. Each cut uses the same operation as a client disconnect,
including loss of messages, monitor notifications and lock cleanup.

The transport links and the pairs of synchronized name servers are
separate. When two groups meet, they make any missing link, resolve
conflicts and copy names within those groups. The smaller of the two
exchanging nodes supplies the local registration. Its owner's node
runs a custom resolver. Copies of the same pid count as one owner.
A third node that stayed apart contributes no names.

The step 96 cases cover both surviving pairs and three isolated nodes,
a subscriber on the third node, a conflicting registration and a
partial heal. The model still assumes an initially synchronized mesh.
It serializes new registrations and exchanges behind pending removals.
The loss reports track links, without OTP's creation ids and expiry
timers. A disconnect during a custom resolver and a node stop with
`connect_all: true` still stop the check as unsupported.

## Step 152. A third node cuts the connection to the owner

In both checks the first node owns the resource and the second is
watching. The third hosts neither service. It disconnects from the
first. Overlapping partition prevention can then cut the connection
between the first two nodes.

* Highlander (step 92) starts its second child when the watcher sees
  the owner go. The original child can still be running.
* Oban.Peers.Global (step 87) can win an election on the second node
  after the first node drops out of its list. After reconnecting and
  synchronizing, both peers can still report leadership. As in step
  87, the notifier is silent and the next periodic election has not
  fired. This check says nothing about how long both will lead.

In the Oban case the second node reconnects to both others. In
global.erl, resolved/5 starts sync_others asynchronously. Even if
all three calls to `:global.sync/0` have returned, the first and third
nodes may still have only one link each. GnMerge can now leave that
connection pending while the caller continues. The partial heal case
in step 96 requires that a node can know a name on the third node
before seeing it in `Node.list/0`.

## Step 153. Horde node membership

The checks run Horde.NodeListener and Horde.Cluster from Horde 0.10.0.
A local GenServer records the membership changes at set_members/2.
This covers discovery and updates up to the call into the cluster.
It doesn't check how the registry or its CRDT merges those updates.

The listener subscribes with `node_type: :visible` and takes a fresh
`Node.list([:visible, :this])` on each notification. A sustained
outage removes the peer and reconnecting adds it again. A quick
reconnect can leave the peer in both updates. Even the list sent for
the nodedown can include it.

On three nodes, b disconnects from c. The first update on a can list
a alone, a with b, or a with c, depending on which links OTP removed
by the time the listener looked. The peer checks compare sorted
membership lists because the order of remote nodes can vary.

## Step 154. The cost of forced steps

How often does TLC generate only one successor? Count every call to
Worker.addElement during an expansion, before filtering on fingerprints
or the depth constraint. Counting only new states would mistake a
choice between a new and a known state for a forced step. A single
successor can still be a stutter.

With one worker and `node_steps: :apart`, time each getNextStates call
and its calls to addElement. The last two columns give the fractions
of total expansion time spent expanding states with one successor
and processing their successors, respectively. The second time is
included in the first.

| Group check | Level limit | States expanded | One successor | Expansion | addElement |
| --- | ---: | ---: | ---: | ---: | ---: |
| `two_conflict` | 45 | 7,773 | 74 | 0.19% | 0.02% |
| `restart_in_flight` | 55 | 5,404 | 128 | 0.67% | 0.06% |
| `three_found` | none | 11,798 | 510 | 1.33% | 0.18% |

The two larger checks use the limits of step 150. The three-node check
ran to completion. The timings exclude startup and time outside the
calls, including dequeueing states. A merged step would still need
to evaluate the code, check intermediate properties and bounds, and
preserve the trace. The measured savings available here are small, so
the kernel keeps the separate steps.

What this does and does not settle. The measurement is of states with
one successor with the steps apart: 1 to 4% of the expanded states (74
of 7,773, 128 of 5,404, 510 of 11,798), so merging a step only where
it is the single enabled one would remove at most that many states,
and that is not worth the kernel changes. It says nothing about the
figure of step 127 (about 70% of the states left with `node_steps:
:together` have a step the reduction lets go first, with other steps
enabled beside it): folding rows of those steps was not measured and
stays open. It rests on an experimental reduction, so it waits for
that reduction's differential tests. The instrumentation of TLC used
here is not in the repository, each check was run once, and two of
the three are prefixes of the search cut at a level (`two_conflict`
has about 149,000 distinct states, `restart_in_flight` about 730,000).

## Step 155. A review of steps 131 to 154, and what it changed

Steps 131 to 154 were made quickly: the notes above for steps 132 to 145
are a sentence each, the whole suite and the slow suite were not run on
any of them, and several were asserted from the model alone. Four
independent reviews read the diffs, ran the new tests and wrote probes
that run the same program in the model and on real nodes. They
reproduced five places where the model had an outcome real nodes do not
have, or lacked one they have, and found tests without controls or
without a real run. This section is what was found and what was done.
The `:global` findings (a registration always waited for the name
exchange of a new connection: an exhaustive pass with one end where two
real nodes gave another 12 of 12 times; and no node registered between a
cut and its clean-up) are covered at the end of this section.

Calls and stops (steps 138, 140, 148). The model now follows OTP more
closely in four places. The worker of an `:erpc` call, multicall or
send_request ends with `exit({Ref, return | throw | exit | error, ...})`
as `erpc:execute_call/4` does, so a process linked to it ends with it
and a monitor reads that reason; a cast's worker ends normally, a call
to the caller's own node without a timeout runs in the caller, and an
invalid module, function or argument list raises `{:erpc, :badarg}` in
the caller. `GenServer.multi_call` and `:erpc.multicall` monitor with a
tag, so what a timed-out multi_call leaves in the mailbox is the tagged
message and not a `:DOWN`; `monitor/3` with `tag:` is modelled.
`GenServer.stop/3` follows the running release: a server that ends with
the stop's reason before answering is a successful stop from OTP 28 on
and an exit on OTP 27, and past the shared deadline `proc_lib:stop/3`
raises `:timeout_value`, as OTP 27 to 29 do. A late acknowledgement of a
stop, a late answer of `:sys.get_state` and a late `GenServer.reply` to
an alias on another node are sent whether or not the alias is still
open, so they reconnect the nodes. A start that times out or fails
removes the caller's link as `proc_lib:sync_start` does, including a
link the child unlinked and re-made in `init/1` under `async_signals`.
Three things now stop the check as unsupported: `:erlang.exit_signal/2`
of a GenServer or gen_statem to itself (what Elixir 1.21 compiles
`Process.exit(self(), reason)` to), `monitor/3` options other than
`alias:` and `tag:`, and Registry registration by a process that itself
linked or unlinked the partition under `async_signals`. Tests: steps
131, 138, 140 and 148 compare each of these with real nodes or one BEAM
(4,000 runs a program in the test; outcomes the model has that were
never seen are argued from the ERTS source in the test); step 140 has
broken variants that the check finds and failures in the middle of a
multi_call; step 96's stop request has a real three-node run. Found on
the way, in OTP: `proc_lib:stop/3` waits `after Timeout - Elapsed`
without looking at the sign and raises `timeout_value` when the
acknowledgement comes just before the deadline (about 210 of 400 runs of
docs/upstream_repro/otp/stop_timeout_value.exs on OTP 27.3.4.6, 28.5.0.8
and 29.1.1). Elixir binds the module and function of an `:erpc`
call in the caller. The timer stub in step 130 needs both spellings of
`send_after/3`. In the Core Erlang of the fixture, Elixir 1.19.4 calls
`:erlang.send_after` with the delay first and 1.20 calls
`Process.send_after` with the delay last.

Replay (steps 139, 141, 147, 149 and the commits between). Replay on
real nodes follows more of what real nodes do and refuses the rest when
the script is written. A lock request that is on a connection ahead of
another packet reaches its lock server with it; a scope of `:pg` is
suspended before a step that ends a connection, so that a read after the
cut still finds the members the model has; a message to a process of an
earlier start of a node is passed on and dropped by the node; the
clients of a restart get their `registered:` names; tagged monitor
messages are compared as they are; a process linked to the worker of an
`:erpc` call ends with the worker. No script is written for
`connect_all: true`, for a stub outside the scenario's modules, for a
lock that the trace still refuses after the holder's connection has
ended, for a read of a scope after a join or leave of its own node has
made it handle a held update, for an order of lock requests that one
connection cannot have, for a timer of OTP's own code that fires (the
time limit of a stop, a start or a multi_call), or for a `:sys` request;
the messages say in plain words what is not replayed. Stubs apply in the
scenario's modules and in the script's copy of `supervisor`, as in the
model. The relay decodes `:pg` payloads safely and closes the listeners
of a node that stops. Every capability has controls: the counterexample
against a changed program (COULD NOT REPLAY), a wrong end (NOT
REPRODUCED), an order real nodes cannot take or a wrong reply or
membership (COULD NOT REPLAY). With 20 runs a case on OTP 28 before the
model changes were merged: 2,199 runs of scripts, each with the verdict
its test expects (1,388 REPRODUCED, 5 OUTCOME MATCHED, 302 NOT
REPRODUCED, 504 COULD NOT REPLAY). Left as a result at run time, because
the script cannot force the timing: a process that goes on for some
steps after a kill from its own node; `:pg` discovery and several
updates handled together. A remote stop after `Node.disconnect` ended
COULD NOT REPLAY 3 of 3 times. The follow-up tests cover both reconnection to a
live server and a stop with automatic connections disabled. In the
latter case OTP can consume the monitor messages before the agent
suspends the caller. Replay checks the exit at the call site.

Regex (the two commits after step 154). The fix for OTP 27 refused one
shape and answered its siblings wrongly (`(((?=a)))a` on "a": the model
a match, `:re` none). Regex: a positive lookahead that can come before
the first character of a match (`((?=a))a`, `(?:(?=a))a`,
`((?=a)|(?=a))a`, `(?=a)a?a`, at any depth, but not `(?=a)a`) is
unsupported on OTP 27, and on later versions with caseless, because
PCRE's search optimization can skip a valid match. A capturing group
inside a lookaround under a repetition is unsupported on OTP 27, where
PCRE keeps what a failed iteration captured. (Before, one shape of the
first kind was refused and its siblings were answered wrongly.) The
cause is inferred from behaviour (PCRE's first and required character
taken from a leading assertion), not read from PCRE's source; the
refusal is by shape and refuses more than breaks. The same wrong answer
exists on OTP 28 and 29 with caseless where the letters differ in case
(`(?=a)b*A` on "A"), which the new generator found. That generator nests
to depth 5: 3,000,000 patterns, no difference from `:re` on OTP 27, 28
and 29 (about half refused on 27, where 1.34 million accepted ones
agree; 24% refused on 28 and 29); with the new rules switched off it
finds the defects. The bar of the older generator for the share of
patterns not refused went from 98.5% to 92% on OTP 27 and 97% later.
Found in OTP 28 and 29: `:re.run` with `global` and `report_errors`
raises a case clause error at the match limit.

Laws (steps 133, 136, 137, 145). The laws did what their docs said, but
most tests passed constants through the model. Each now has a small
concurrent program whose buggy variant the checker refutes by an
interleaving, a time limit or a kill, and whose repaired variant passes:
a retry after a timeout against a ledger with and without request ids
(24 and 30 states); a server killed between its answer and its write,
started again from its disk (258, 151); two lease holders and a store
that checks, ignores or copies the fence (94, 95); a worker stopped in
the middle of a job (2,801 and 3,495 for the two faults, 1,383);
replicas without and with tombstones (617, 676); a reader of two
replicas without and with a session version (1,672, 1,895); a put that
timed out and was applied, left out of the history or given as pending
(22, 23). `fenced_writes/1` accepts a store that records the writer's
own token as its fence; the new `fenced_in_order/1` does not need the
fence. `linearizable/3` with pending operations agrees with a search
over all subsets and orders on 40,000 random histories.

The comparison of `node_steps: :together` with the steps apart (steps
132, 144). The generated programs were straight lines: with either fault
of step 131 put back into the kernel, all of them still agreed, and only
five fixed templates found the faults. Programs are now grown from a
grammar with loops (a send to a process that is gone or to a name nobody
has, a sleep of no time, a receive that times out at once, a poller),
links, cuts and a process that crashes on a message that may still be on
its way. The side with the steps apart is forced whatever the
environment says, and the share of programs that really take the steps
together and reach a verdict on both sides is asserted (at least half).
The first version of this text gave the share of reduced programs only
(78% of 300), which counted comparisons without a verdict, and its
detection counts (4 of 12 and 1 of 12) were those of seed 1: seeds 2
and 3 gave 0 and 0, and 1 and 1. Since step 175 a quarter of the
programs is made for each of the two faults; the numbers are there.
The comparison runs TLC with one worker. With four,
a choice between exiting after a send and sending
twice to a mailbox bounded at one can report either `NoCrash` or
`GlaNoHalt`, whichever TLC reports first. A cover entry that one side
reports as not known matches anything.

Claims corrected. Step 153 exercises `Horde.NodeListener` and
`Horde.Cluster.set_members/2` against a server of the fixture: no
registry, supervisor or CRDT of Horde. Step 154 (see there) measured
states with one successor with the steps apart, not the rows of steps
that the reduction lets go first. "1,200 successful reproductions" was
60 cases with 20 runs configured, read from the totals of the test runs;
the counts above are of runs of scripts.

Not run when this was written: the slow suite; the differential
generator at the size of scripts/fuzz.sh; the replay tests of steps 130,
131 and 147 on OTP 27 and 29 after the last replay change.

The ordering of `:global` registrations (steps 81, 83, 87, 92, 96,
151 and 152). The old model made a registration wait for the exchange
of names on a new connection. It also made disconnection and removal
from the name servers' lists one step. Now each name server handles
its own notices. A registration can win the race with the exchange,
or reconnect to a node still on the list. The latter explains how two
Highlanders can both keep a child even with a single agreed owner.
The two-node fixture delays nodedown with name monitors, so the owner
monitor goes down while the old list is still in use. With a named
child and a sync before its claim, the second supervisor can instead
fail to start the child because the first still has its name. The
client that expects a successful start then exits before it can tell
its peer to proceed. This is a deadlock of the fixture. The finishing
runs still agree on the child's node or on the absence of a child.

Only a new connection starts an exchange. Treating every contact with
a lock server as a new connection let a delayed exchange reconnect the
Oban peers during the partition. A pending lock request also has a
step of its own while the caller waits, so a spent timer alone does
not make that state stuck. The three-node Oban cut uses a seeded search.
The three-node conflict check in step 96 stops at the deadlock and
does not enumerate all finishing runs. The separate rejoin check
collects all four combinations of the name and link in the global
group of scripts/slow.sh. The guide lists the remaining approximations
of the name servers.

## Step 156. Replay of global names and three shared nodes

The script runs the peers' name servers. On two nodes it enables sharing
for a trace that uses global names. On three it follows `connect_all:`,
including OTP's prevention of overlapping partitions. The initial mesh
is synced before the clients run. The script holds the actual reports of
lost connections and requests to disconnect on their connections. A
report can be forwarded to the third peer before the disconnect reaches
it.

The caller stops before a name operation and at its answer. The script
compares both, checks the owners on each peer for a finished law and
checks the links. A call delayed by the model stops at the call site
until the registrar can go on. A private copy of OTP's `:global.send/2`
has separate stops for lookup and send. The servers choose their own
order of internal table writes. A trace that needs another order can
fail to replay. A custom resolver and a registrar that reconnects using
its old list of peers still get no script.

The two registrations in step 155 can both succeed before the new
connection exchanges names. The model describes a kill from the winner.
On the connection it is a kill from the resolver, a separate process.
The script checks its direction, recipient and reason and waits for
the losing process to end. The controls in
`test/step156_global_replay_test.exs` change a registration answer and
the name looked up by the client.

## Step 157. Accounting for requests and messages

A client sends a batch with a repeated id. The server answers one
request and rejects the other. The client collects the answers up to
an end marker. Omitting the rejection fails `requests_accounted_for/2`.
A second reply behind the end marker leaves the collected answers
unchanged and fails `quiescent_mailboxes/1` for the live client. The
first law counts each logical request once. Neither is a liveness
property. A caller that waits forever needs the deadlock check.

## Step 158. Chains of preferred steps

Step 154 counted states with one successor with the reduction off.
Here the question is how often the next state also takes a preferred
step with `node_steps: :together`. In temporary copies of the kernel,
a counter outside `VIEW` started at zero, advanced on the nonempty
`gla_c` branch of `KernelStep`, and reset on all other steps. Each
evaluation recorded the incoming count and whether that branch was
taken. A continuation is a preferred step with a positive incoming
count. The longest chain includes the current step.

One worker, TLC 1.7.4 on JDK 21, the generated scenarios with the
current kernel and far steps enabled. Highlander reached its violation.
The other rows are breadth-first prefixes of 125 seconds each. At a
join the count belongs to the first path TLC kept. The counts are
evaluations, not distinct states or a prediction of runtime saved.

| Scenario | Evaluations | Preferred | Continuations | Share of all evaluations | Longest |
|---|---:|---:|---:|---:|---:|
| `group_three_cut` | 36,022 | 24,998 | 10,206 | 28.3% | 13 |
| `group_restart_in_flight` | 37,536 | 18,404 | 5,860 | 15.6% | 6 |
| `highlander_third_cut` | 29,609 | 5,823 | 191 | 0.6% | 2 |
| `oban_peer_heal_all` | 149,672 | 0 | 0 | 0% | 0 |

Separate Java Flight Recorder profiles without the counter, up to 60
seconds per case. The table counts the top frame of each execution
sample of the TLC worker. Both Highlander runs stopped at the same
violation after 123,943 generated and 35,238 distinct states.

| Scenario | Worker samples | Tool.evalApplImpl | Context.lookup |
|---|---:|---:|---:|
| Group cut | 3,203 | 1,432 | 759 |
| Group restart | 3,009 | 842 | 666 |
| Highlander | 1,424 | 321 | 269 |
| Oban | 3,969 | 1,212 | 836 |

Group's three-node cut is the first place to try shortening chains.
A preferred step can still have several outcomes, and intermediate
states can expose a crash, a bound or a failed property. No steps
were merged. The Oban prefix gives more reason to investigate
expression evaluation and lookup there.

## Step 159. GenStage across a connection

`test/step159_gen_stage_test.exs` runs GenStage 1.3.2, its buffer,
utilities and demand dispatcher. No GenStage function is stubbed.
The fixture lists the targets of apply/3 whose module and function
are both variables. A producer on one node and a consumer on the other
start through GenStage. The consumer subscribes with manual demand
and asks for one event at a time. Its client cuts the connection
after two events. The only finished observation has events 1 and 2
and cancellation of the temporary subscription with
`{:down, :noconnection}`. Two real nodes give the same result.
Omitting the second ask deadlocks the client in the model. This is
a control in the application, not a bug in GenStage. The check covers
one subscription and no resubscription or buffered backlog.

## Step 160. Reuse the segment of a preferred step

On a chain of preferred steps the kernel used to run each selected
segment twice. `GlaFirst` settled the segment to classify it, then
`Run`, `Recv` or `Receive` settled it again. The candidate now carries
the settled value into the action. It lasts for just that step. A wake
has no prepared value. The actions still check their guards and update
the mailbox, and TLC still sees every state, bound and trace entry.

For the three-node Group cut from step 158, a temporary invariant
`TLCGet("distinct") < 12000` stopped TLC at the same prefix each time.
One worker, TLC 1.7.4, JDK 21, 2500 MB heap, node and far steps enabled.
The first pair ran the old kernel first (56 s, then 47 s), the second
ran the new one first (46 s, then 57 s). All four generated 17,236
states with 337 still queued. Both pairs gave the same 420 states
in the trace after ignoring kernel source line numbers. The mean
elapsed time fell by about 18% on this prefix. These runs stopped
before completing the search.

## Step 161. GenStage resubscription with a backlog

The producer returns three events for one unit of demand. After the
first event the consumer uses `GenStage.sync_resubscribe/4` with the
old tag. It sees cancellation of that tag with `{:cancel, :replace}`
and receives events 2 and 3 under the new tag, one per ask. The
producer's local client reads `GenStage.estimate_buffered_count/1`
after each event and before the next ask. A remote call here would
trip `GlaNodeStepsOk` and repeat the check with steps apart.

The counts were 2, 1 and 0, both in the model (914 distinct states
apart, 908 together) and on two real nodes. Asking on the old tag
instead leaves the client waiting for event 3. This control tests
a caller mistake. The scenario replaces a subscription on a live
connection and keeps the backlog within the configured buffer size.

## Step 162. Expression evaluation and context lookup

Repeated the three-node Group cut prefix of step 160. One trial
split the generated `Step` dispatch by membership in constant sets of
program counters, halving the range down to leaves of at most 48
cases. Another moved the shared `Calm` scan outside `GlaKind` and
considered only living processes.

With Java Flight Recorder on JDK 21, the dispatch tree reduced samples
with `Tool.evalApplImpl` at the top from 813 of 2,057 to 246 of 1,705.
But `SymbolNodeValueLookupProvider.lookup` then accounted for 411
samples, in addition to 427 in `Context.lookup` (497 in the original).
A smaller share for one method does not establish a faster search.

Separate runs used TLC 1.7.4, one worker, seed 7, fingerprint 20, a
2500 MB heap and `-XX:ActiveProcessorCount=2`. Order was original,
guards, tree, then the reverse. Other tests ran during some measurements.
All reached the deliberate 12,000-state cutoff with 17,236 generated
and 337 queued.

| Variant | Wall seconds | User CPU seconds |
|---|---|---|
| Original | 80.67, 78.77 | 125.01, 125.48 |
| Shared guards | 79.23, 79.62 | 126.29, 125.05 |
| Dispatch tree | 86.62, 81.72 | 136.00, 133.12 |

Neither change showed a convincing saving. The kernel keeps
the existing dispatch and guards.

## Step 163. Demand across failure and reconnect

Five two-node checks use GenStage 1.3.2 and its demand dispatcher.
A killed producer cancels a temporary subscription. When a consumer
dies with one request outstanding, the replacement uses the outstanding
demand. The monitor may reach the consumer after it has died, giving
`:noproc` instead of `:killed`.

A separate check dispatches an event before cutting the link. The
model includes both loss and delivery. The consumer waits for
cancellation, reconnects and subscribes with a fresh tag. This time
the producer gets new demand. With capacity two and a batch of four,
`:first` and `:last` retain opposite halves and report two discarded.
Each check compares three runs on real peers with the modeled set.
That comparison does not require every modeled order to occur.

## Step 164. Competing consumers and a pipeline

On one node the demand dispatcher permits both assignments of two
events to two subscribers. Broadcast gives both subscribers event 1.
Withholding the second subscriber's demand deadlocks the client.
The partition dispatcher routes events 1 and 2 to different partitions
using the fixture's hash function. In a separate pipeline a producer-
consumer multiplies the event by ten before ConsumerSupervisor starts
a temporary worker. The four successful cases also run on the BEAM.

## Step 165. History laws and packaged examples

A two-node feed exercises six laws. Negative controls overdeliver, send
after cancellation, serve a stale read, lose a disposition, miss a
recovery deadline or reverse a dependency. Recovery is measured in
probes. Pending operations already fit `linearizable/3` and count
toward its limit of four. The step 137 tests include a timed-out write
and comparisons with a brute-force reference.

The step 157 checks now load the packaged accounting example. The
counter scenarios resolve both source and property files beside
the scenario so they also work from a dependency.

## Step 166. Request collections, RPC and remote spawn

The collection maps a request reference to its tag and user label.
The return value or exception carries the label and the remaining
collection. Waiting can leave a request in the collection. Receiving
with a timeout abandons the outstanding requests. The RPC wrappers
use the same workers and translate results to OTP's RPC convention.

The two-node tests compare successful calls, error replies, collections,
unlinked spawns and broadcasts with real peers. A caller that assumes
success crashes. A remote spawn uses a private acknowledgement in the
model to return the pid. It needs a spare mailbox slot, a connected
peer and no cuts, halts or overlapping partition prevention.

## Step 167. Monitoring a process group

A monitor gets a snapshot of the scope's current view. A remote
change is reported when that scope sees it. A member's death sends
a leave notification, and demonitoring flushes that reference's
notifications. OTP 29 acknowledges an unknown reference where older
versions return false. The model refuses duplicate watches by one
observer and remote batches with several membership changes under
observation. These monitors are outside distributed replay.

## Step 168. Registering and reading on one Horde replica

The test starts Horde.Registry 0.10.0, including its supervisor,
RegistryImpl, ETS tables and DeltaCrdt's causal CRDT and AWLWWMap.
The model stubs the clock, replica id, periodic timer, telemetry and
Merkle index used for peer repair. It checks one replica only.
Computed calls to a fixed module can now reach a recursive function
already being compiled.

Registration can return before the registry handles the CRDT diff.
An immediate lookup gave either no entry or the registered value.
After a call to the registry for its members, the duplicate was
rejected and both stores had the value. Removal cleared both. The
BEAM comparison samples the same sequence on fresh keys without
requiring both schedules to appear on every run.

## Step 169. State machines on the replay peers

Run the installed gen_statem loop. Check the callback event, state,
data and result for both callback modes. A next_event queued by a
callback takes no message from the mailbox. The controls change
the cast sent by the client.

## Step 170. A timer that really fires

A start_timer to self for up to two seconds records the peer's
reference and payload. The script waits for that exact message,
including for a multi_call that times out. It compares cancellation
by reference and success, since elapsed milliseconds vary. OTP 29
pauses timers on suspension. The process waits at the ETS gate
instead once it starts a timer. No timeout message is synthesized.
Longer timers, send_after and expired stop or start deadlines remain
outside this replay.

## Step 171. Resolving a global name

The real resolver stops on entry with the name and the two owners.
The script matches it to the modeled worker and checks the result.
Changing the selected owner fails replay. A stale list of peers used
by the registrar still gets no script. After a disconnect the script
cannot require the name server to answer the registrar's query before
it processes nodedown.

## Step 172. OTP 27 compatibility

The nested regex generator at seed 166 found a PCRE 8 search
optimization for (?=b)^b[^a] with multiline. Disabling start
optimization restores the match. The model refuses that family on
OTP 27. The same seed then passed with ten million nested cases.
The upstream test helper now separates compiled source files by
version pair. Loading Horde compiled with OTP 29 on OTP 27 had
failed with a corrupt atom table.

## Step 173. Overflow before a crash

A row of preferred sends to a remote name can hit the mailbox bound
before a pending message causes a crash. Retry the ordinary order
once with the same bounds, recording the overflow as the reason for
falling back. A retry cannot promote an overflow to a pass. The loop
control now requires the original bound and the crash on retry. The
generated comparisons no longer excuse a difference at the bound.

## Step 174. Replaying collected requests, RPC and broadcasts

The installed erpc code already handles the labelled responses with
the stops on individual workers. A private copy of rpc calls it, so
the installed release translates errors. Private copies of the two
abcast implementations stop at the individual sends. Remote Node.spawn
has no counterpart to the model's private acknowledgement and is
refused before writing the script.

## Step 175. A review of steps 155 to 174, and the reduction

Four independent reviews of steps 155 to 174 compared the claims with
the code, with real nodes and with the logs of the release runs. They
reproduced one false pass, one wrong counterexample and a replay that
said REPRODUCED for steps the nodes had not taken; steps 176 to 178
are the corrections. Release claims that did not hold: the six-pair
matrix was pieced together from hand-made partitions at two commits,
one slow group of twelve had run, and the replay repetition had run on
an uncommitted tree. The package is not on Hex; the guides now show
the git dependency.

With `node_steps: :together` a process that made references, unique
integers or timers for ever could keep all others from running: the
check ended inconclusive at the integer or stack bound, or did not
end, where the steps apart find the crash at 47 distinct states. Every
such step is now counted, so a row of preferred steps always ends (at
most 16 counted steps); the argument before showed only that a row
cannot come back to a state. Generated and distinct states are the
same on all 35 checks of step 127. A reduced search that stops at any
bound, budget or time limit is done again with the steps apart; the
first stop is recorded and never becomes a pass. A vacuous end is not
retried: that search was exhausted, not stopped.

The generator found the two old kernel faults mainly on seed 1. A
quarter of the programs is now made for each fault. With a fault put
back, 3 or 4 of the 12 default programs differ for each fault on each
of seeds 1 to 5, and the acceptance tests require a find on each of
three seeds. On the present kernel none of the 60 programs of these
seeds differs: 51 took the steps together, 58 reached a verdict on
both sides, 50 did both, and that last share is what the test asserts.
Two-node cuts that stay reduced have fixed tests (distinct states
apart and together: 50 and 32, 243 and 164, 2579 and 918).

`:gen_server.abcast` with a node that is not an atom, `Node.spawn` and
`:erpc.cast` with a function of the wrong arity follow real nodes. A
`:pg` monitor stops the check only for two changes that a monitor is
to be told of; changes in groups nobody watches no longer count.

Not run: the new row and cut tests on OTP 27 and 29.

## Step 176. Global names: starts, signals before a cut, the lock

A server started under `{:global, name}` wrote the name on all nodes in
one step. A check passed with one end where real nodes, with the other
name server held, show the other (8 of 8). The new process now
registers itself with the steps of `:global.register_name/2`, and a
failed `init/1` removes the name step by step; GenServer, gen_statem
and Supervisor. On one node it stays one step.

When a name server asks for a disconnect, only messages sent before
the request were kept; an exit signal was dropped, which gave a
deadlock real nodes do not have (8 of 8). Exit signals, links,
monitors, DOWN and replies now arrive, in order.

Found on the way: the registrar and the two sides of an exchange
connect again to delete their lock, so a cut during either is mended
(real nodes: 2 of 3 and 7 of 7; without a registration 2 of 2 stay
apart). A registration that arrives without its lock takes the old
name away. A third node that is late no longer holds up the next
exchange. A registration by the largest node was refused because of
an exchange that cannot have started; that `:no` end is gone, and the
name conflicts of steps 81 and 83 have one verdict each, with the hang
forced on real nodes (4 of 6, 4 of 6, 3 of 6).

A name server can handle another node's report before its own earlier
nodedown: traced on a real mailbox, 6 of 18 runs with many monitors.
The model keeps that order.

A result whose ends were not collected has `terminals: nil` and
`terminals_reason`, and prints "NOT KNOWN"; it was an empty list.

Cost: three-node checks with names have up to about three times as
many states (told 20,088 to 49,768; watches_third 94,822 to 237,330).
The exhaustive check of a rejoin's ends did not finish in 1,500 s and
is replaced by one search per end. Not modelled: more than one
exchange at a time through resolve and apply. A program's own lock on
the resource `:global` is unsupported.

## Step 177. Replay follows the name servers and real timers

A script treated the name servers' steps as nothing: with all six
removed, or with the exchange moved before the second registration, it
still said REPRODUCED. Each message the real name server handles is
now gated, and after every step and at the end each server's names,
known nodes and pending removals are compared with the model. The
release of the lock is a step of its own. A report handled before the
server's own nodedown is replayed by keeping the nodedown back. An
unknown name-server step, a node stop among global names, a late
registration and an order the script cannot force are refused when the
script is written.

A real timer could fire before the trace's step. A timer under 1,000
ms with steps before it fires is refused when the script is written
(too slow in 27 of 40 runs at 150 ms, 1 of 40 at 300 ms, none at 600
and 1,000 ms, under load). The step at which a timer fires observes
the firing. An error inside a script ends with COULD NOT REPLAY.

A killed script could exit with 0: the trap was set after the script
had compiled its modules. It is now the first statement (750 of 750
kills gave 143). A kill before the VM has read the file still gives 0
and no verdict line; status 0 counts only with a verdict.

Twenty runs of every script on OTP 28, before the last two changes:
5,027 script runs, one unexpected (a node that did not boot). Known
limit: the arrival of a signal nobody looks at can be dropped from a
script without changing its verdict.

## Step 178. Tiers, three pairs, and what a release waits for

`mix test` and `scripts/check.sh` run a fast tier; `scripts/matrix.sh`
runs the full tier on three pairs (Elixir 1.19 on OTP 27, 1.20 on OTP
28, 1.21 on OTP 29), in eight VMs with a source copy each. Tests with
tight real-time limits run serially afterwards. Checks of other
projects' code have their own script, `scripts/upstream.sh`; no push
and no release waits for them: they are evidence for the guides, not
tests of GLA+. `scripts/fuzz.sh` is an optional larger campaign of
the generators.

Measured after step 179, one pair at a time on a shared machine: the
fast tier 158 to 184 s (432 tests), the full tier 1,119 to 1,132 s
(1,711 tests on OTP 27, 1,712 on the others), no failure on any of the
three pairs. Before the tiers and step 179 one pair took 68 to 71
minutes in eight VMs and more than 88 serially. Step 75 is divided
among three files. GLA+ has no `:slow` test of its own at present.
The generated Registry programs do not notice a reversed `keys/2`
order.

## Step 179. What TLC did before the first state

Before it explores, TLC 1.7.4 decides for every definition without
parameters, in each module that has it, whether it is a constant, by
walking its body with all operators unfolded and nothing remembered.
For `Next` and the four definitions under it that took 4 to 6 s, 70 to
85% of a small check. A definition with a parameter is not asked
about, and an operator given as an argument is not followed, so the
steps now have an unused parameter and `Next` takes `LocalStep`
through `Via1`. A new definition that contains the whole step needs
the same. TLC's C2 compiler starts later, which saves CPU in a run of
a second and costs a long check 0.5 to 2 s. The driver returns at
TLC's last line instead of waiting 0.4 s for the JVM. A vacuous check
no longer runs the probe a second time.

One TLC run of a small check: 5.4 to 7.0 s before, 1.5 to 1.8 s after;
CPU 7 to 9 s before, 1.7 to 2.2 s after. 166 checks of 27 test files
gave the same verdicts, counts, ends and traces
(`scripts/compare_checks.sh`); 11 vacuous ones differ only in the
probe run. The fast tier on 1.20 went from 1,366 s to 457 s, run back
to back under different load.

## Validation before beta.2

On the tree after step 179, with the three pairs 1.19.7 on OTP
27.3.4.21, 1.20.5 on OTP 28.5.0.11 and 1.21.0-rc.0 on OTP 29.2.1.

- `scripts/matrix.sh`: 1,711, 1,712 and 1,712 passed, none failed, in
  1,150, 1,163 and 1,160 s.
- `scripts/check.sh` with dialyzer: 432 passed, none failed.
- Replay with `GLA_REPLAY_RUNS=20`: the ten replay files on OTP 28,
  179 tests and 5,477 runs on real nodes; the name-server and timer
  files (steps 156, 171 and 176) on OTP 27 and 29, 32 tests and 1,520
  runs each. No test failed.
- `mix docs --warnings-as-errors` and `mix hex.build`; the unpacked
  package as a path dependency of a new project ran three examples
  with the verdicts their files state.

Not checked here: the install as a git dependency, which needs the
tag, and `scripts/fuzz.sh` at full size, which is not a gate.

`mix format` of Elixir 1.21 indents a `do:` after a wrapped condition
one column further than 1.20 does. The one place it showed, in
`models/regex.ex`, is now a block, which both format alike.

## Step 180. Laws on programs that race

Most laws had been shown on programs that go wrong in nearly any order.
Seven examples now go wrong only in some interleavings. Each has two
scenario files that differ in the program and in nothing else, which
the test compares: the original has a counterexample of the law, the
repair passes exhaustively. `cover:` or `cover_finally:` says that the
repair met the situation the original fails in. A third check runs the
original without the race (the other party left out, or its steps put in
order) and passes exhaustively. No law was added or changed.

| Example | Law | Trace | Repair, distinct states | Without the race |
|---|---|---|---|---|
| `late_reply` | `at_most_once_per_request` | 20 | 42 | one buyer: 9 |
| `stale_answer` | `quiescent_mailboxes` | 26 | 120 | one caller: 14 |
| `shared_demand` | `demand_respected` | 9 | 161 | either publisher alone: 11 |
| `cancel` | `no_events_after_cancel` | 11 | 528 | cancelled after the dispatch: 102 |
| `replica` | `read_your_writes` | 10 | 39 | read after the replication: 32 |
| `transfer` | `fenced_writes` | 9 | 94 | no transfer: 14; transfer first: 17 |
| `shutdown` | `clean_handoff` | 17 | 2,010 | stopped when idle: 222 |

A check takes 1.2 to 2.8 s, translation included; the 23 of
`test/step180_racing_laws_test.exs` take 39 s, so the file is in the full
tier. The first two use `clock: :quiet`: a server needs 30 ms for a
request and its caller waits 50, so a timeout comes only when another
caller was served first.

`replica` uses `read_your_writes` and not `monotonic_reads`: its session
writes and then reads once, so there is no earlier read to go back from.

What a law is told decides what it sees. `demand_respected` keeps an
account for each tag: the publishers share one demand, so their batches
have one tag. With a tag for each publisher the fault would not be in
the history. `no_events_after_cancel` sees the order in which the
subscriber handled its messages. A subscriber that takes the
confirmation out of its mailbox before an older event would record a
violation that the feed did not cause.

Found on the way and not changed:

- `Process.monitor(pid, alias: :reply_demonitor)` stops a check as
  unsupported (step 29). `stale_answer` uses `alias: :demonitor` and
  gives the monitor up itself.
- A replay script for one node does not compile when a server is listed
  before one that its argument names (`servers: [aa: {A, {:pid, :bb}},
  bb: {B, nil}]`: `undefined variable "p_bb"`). The check itself is not
  affected. The examples list the named server first.
- A replay script for one node does not show the faults of
  `stale_answer` and `replica`: its timers are real, and its turns are
  coarser than the model's steps, as `GlaPlus.Replay` says. Without the
  script the BEAM shows both: the stale answer with two callers, the
  stale read once in 100,000 runs, and never in 100,000 of the repair.
- A trace says "callee is dead" where a local call times out
  (`late_reply`, step 11). The exit reason on the same line is right.

## Step 181. Registry keys order and what a replay verdict shows

Elixir documents `Registry.keys/2` as "in no particular order". The
real order is the newest registration first: the keys of a process are
in one ETS table of type `duplicate_bag` under its pid, `:ets.select/2`
gives them oldest first and `gather_keys/3` turns the list round.
Measured on 1.19.7 with OTP 27.3.4.21, 1.20.5 with 28.5.0.11 and
1.21.0-rc.0 with 29.2.1, with random registrations, removals and refused
registrations, up to 5,000 keys of a process and 1,000 to 3,000
processes: `:unique` and `:duplicate` with 1, 2 and 8 partitions never
gave another order. `{:duplicate, :key}` gives the same with one
partition and another order with more (the keys of one partition after
those of the other); the model refuses that kind. So the model, newest
first, is right and stays, but an order that Elixir does not promise can
change with a release: the generated programs would then differ.

Of 192 generated programs (16 of each of the two old generators, on six
seeds) one could notice a reversed `keys/2`: the others never ask a
process that has two keys. A generator of its own now has each process register
two or three keys first, and reads the keys of all in order, with 1, 2 or
4 partitions. The programs of the older tests are the same for a seed as
before. With `keys/2` reversed in a copy of the kernel, the first program
of each of the seeds 1 to 5 differs, and only in the order.

A false pass found on the way: the model has one partition whatever
`partitions:` says, and gave `lookup/2` and `dispatch/3` in the order of
registration. In a `:duplicate` registry with more partitions the real
order goes by the partition of each process (`partitions: 4`, values 1 to
4 by four processes: `[2, 3, 4, 1]` on 1.20.5, `[1, 2, 3, 4]` in the
model), and `dispatch/3` calls its function once for each partition with
entries (`[[1], [3], [2, 4]]`). Both now stop the check as unsupported
when the entries of the key belong to two or more processes. On the three
version pairs the same random operations of four processes ran on
registries with 1, 2, 4 and 8 partitions (300 rounds of 25): only these
two gave anything else than with one partition, and only for two or more
processes. The entries of one process came in the order of registration
and in one call. `:unique` registries, `values/3`, `keys/2`, `count/1`
and the rest never differed. The model remembers the partitions beside
the registry's metadata, under a key that `meta/2` does not take, and
reads it only when a key has several processes: one step more for such a
lookup (at most 1.3% more states in 14 checks), none for others. No
existing scenario or test stops.

OTP 27 (27.3 to 27.3.4.21) can abort with `shrink() Assertion failed`
in `erl_db_hash.c` when 64 processes register and unregister in a tight
loop; OTP 28 and 29 did not in the same run.

The guide "Distributed scenarios" now says for each replay verdict what
was forced, what was compared and what was not. `REPRODUCED` is the
violation seen on real nodes together with what the script compares, not
every transition of the trace: to whom a message goes is not compared at
the step that sends it, nor are the arguments and results of calls such
as `Process.monitor/1`, `Process.whereis/1` or a use of ETS, and that the
run is over is the model's word. On one node the verdict is about the
`replay:` entry alone: with `replay: [alice: {:ok, :ok}]` the lost update
example says REPRODUCED, and nothing of the violation was looked at. The
guides say so; the script is as it was.

## Step 182. Replay of servers that name later servers; what a failed call is called

**Replay on one node.** The script started the servers in the order of
the list, each with `GenServer.start` and its `init/1`, and bound the
pid afterwards. A server whose argument named a later one was an
undefined variable (step 180), and so was a server that named a state
machine, itself, or one that named it back.

In the model all processes of the scenario, with their pids, are there
in the first state, and the segment of an `init/1` is a step like any
other: it can come after a client has sent its first call, and it can
wait for the answer of a server whose own `init/1` has not run. The
script now does that. Each server is a process of `proc_lib` that waits
for its argument; when all pids are bound it is given the module and the
argument, and goes on in its first turn through `:gen.init_it/6`, the
function that `GenServer.start` spawns. What `init/1` may return or
raise is therefore still OTP's to handle. No order of the list and no
mutual reference needs a refusal.

Two results of the old order are gone with it. An `init/1` that calls
another server of the scenario could not be replayed even in the right
order, because that server was suspended; and an `init/1` that gives no
server ended the script with an error, where the trace has the exit.

The replay on nodes had the mechanism already (a server stops before its
`init/1` and is given the pids there) and replays the same scenarios.
Client arguments and registered names use pids that are bound by then.
The one other place was the expectation, `replay:`: `{:pid, name}` in a
value was compared as that tuple, so a state with a pid in it was NOT
REPRODUCED, on one node and on several. It is the process now.

`test/step182_replay_forward_test.exs`: one program with two
counterexamples that need the `init/1` at different moments, a server
and a state machine that name each other, an `init/1` that stops, and
the first two on two nodes.

**The text of a trace.** The kernel names three endings inside one node
alike (`act |-> "down"`): the server died, the call timed out, the start
timed out. All were printed as "callee is dead". The exit reason does
not decide it, since a server can exit with `:timeout`; the count of
timeouts (`sys.ctmo`) does, which only the last two raise. The texts are
now "callee is dead", "the call times out" and "the start times out,
spawned1 is killed". A caller that catches the exit was said to EXIT,
and went on in the next line; it now has "the call exits with", as calls
between nodes have had. Steps, states and verdicts are as before.

Not changed: a call to a process that is gone already ends in the step
that makes it. When the exit is caught, that line says only "calls srv
with :ok", and the `:noproc` is seen in what the caller does next.

## Step 183. What real name servers do around a cut

The guide said that on three nodes two exchanges of names can overlap in
an order the model does not have. Nine probes on real nodes (OTP
27.3.4.21, 28.5.0.11 and 29.2.1) looked for what that means. OTP's code
ran unchanged; a debug function of `:sys` wrote down each message of the
name servers, delayed it by a random time, or held the server in front
of it.

**What was found.** Without a lost connection two exchanges never
overlapped: 0 of 676 runs on each release, with delays and without, and
0 of another 280. Any two pairs of three nodes share a node, and each
node has one process that locks for it. After a cut the rest of the
exchange that was cut can run beside a whole one with the third node.
That was seen only with a server that was held. The probes found three
other things, which the letters B, C and A stand for below.

**B, closed in this step: names are applied after the cut.** Two nodes: a
has the name `:n`, they connect, and the connection is cut while the name
servers exchange names. If the last message of the exchange (`resolved`)
is in c's mailbox by then, c still inserts a's name, and its monitor of
the process connects the nodes again. When a has unregistered `:n` in
between (`:ok`, and `whereis_name` gives `:undefined`), the next exchange
brings the name back to both nodes: 30 of 30 runs on each release. When b
has connected to a and registered the name itself (`:yes`), the resolver
kills b's process: 30, 29 and 29 of 30 runs on 27, 28 and 29. In the
other two b's request had to wait for c. The model dropped the message at
the cut and passed both programs.

`test/support/probes/global/after_cut.exs` holds each end in front of
each message of an exchange, cuts, and lets it go on (five runs of each
of 32 cases on each release; `name_comes_back.exs` has the program
above). In every case the server handled the messages it had, and the
nodedown of the connection last. The nodedown is what makes a session
out of date (`handle_nodedown/2`, `reset_node_state/1`), so a `resolved`
before it has a valid tag. The three releases do the same but for one
row:

| held in front of | then, before the nodedown |
|---|---|
| `init_connect` | the other node is pending |
| `set_lock` | the lock is given |
| `lock_set`, `lock_is_set` | nothing that a program can see |
| `exchange` | the resolvers run, and a kill is sent; no names, the answer to this never comes |
| `exchange_ops` with `resolved` behind it, or `resolved` | the names are inserted, the node is listed, the resolver's work is done. The nodedown takes the node out; the names stay |
| `del_lock` | the lock is given back |
| `new_nodes` on a third node | the names are inserted and the nodes listed. On OTP 29 not the names: its monitors have `[priority]`, so the `:DOWN` of the process with the lock overtakes the message, and without the lock names are dropped |
| `in_sync` | no names |

An end that has `resolved` before the nodedown always applies it, on all
three releases; behind the nodedown it is dropped (`resolved` in
`global.erl` compares the tag; `new_nodes` compares nothing). The
nodedown itself has no priority. While the held server had not gone on,
the other node could mostly unregister the name at once if it had applied
the exchange itself or has the smaller name. With the larger name its
lock is the last one deleted, after an answer from the held server, and
the call mostly waited; but not always, since the answer is not waited
for when the connection for it is not made. The same goes for an
exchange of that node with a third one: with the server held it had been
made after 1.5 s in 6, 6 and 8 of 10 runs where the node had applied, and
in 1, 1 and 4 of 10 where it had not. So the model does not have the
other node wait.

**In the model.** `sys.gnLate` had the `new_nodes` that comes over a new
connection. It now also has what was in a mailbox at a cut: `"gn_own"`, the
`resolved` of an end that had not applied the operations; `"gn_told"` and
`"gn_cut"`, the `new_nodes` that such an end sends on, or that a third node
has from a node it has lost. A message of the kind `"gn_own"` or `"gn_cut"` is
handled before the nodedown of its connection or not at all (then it was
lost on the way). It carries the nodes that stay locked until then.
Without a global name on any node nothing of this is kept: what the late
message says about nodes could connect them again, but a partition of
three nodes without names took more than 300 s with it, where it had
49,768 states. The guide says so. Three more differences: the node that
closes the connection itself drops the message (it has ended the session
before; not looked at on real nodes with a held server); the model can
connect the two nodes again before either end has handled what it had,
which was not seen on real nodes, and gets no replay script; and a
registration whose request is in a server's mailbox at the cut is as it
was before this step.

The checks that were there keep their verdicts. The full tier of the test
files with `:global` names has 407 checks, of which 8 have more states
(`three_nodes_global_pair_wait` and `shared_waits`, which are the same
program, 146,360 before and 241,764 now; `three_nodes_global_heal` 68,673
and 82,531; the other five less than 0.2 % more), and two random searches
find another trace. The program on two nodes had 600 states and passed;
it now has a counterexample at 785.

Programs without `:global` were to stay as they are, and one trace did
not: a map was printed with its keys in another order. TLC orders strings
by where it has read them first, and the new definitions had a name that
was also a key of that program's map. The new names, fields and texts of
the kernel begin with `gla_` or `gn_` for that reason.

**The replay.** The script holds the server that applies late in front of
that message, cuts, and lets it go on at its step. Where the trace has an
end not apply, the script's connection keeps the message back and loses
it with the cut. The names are compared after each step as before, so
`REPRODUCED` has seen the name come back. A cut before the names are
decided, or with a third node in the exchange, still gets no script. Of
60 random counterexamples of the program on three nodes 12 to 13 got a
script. The others have, most often, a registration during an exchange
or a report that arrives after its connection has ended.

**C, not modelled: a name lost on a connected node.** Nothing is cut while
three nodes connect. The session of x with y is cancelled by a message of
z that lists y (`in_sync`). The answer of y to x's first message then
looks out of date to x, which begins anew (`restart_connect`) and for
that removes the names of y's node (`delete_node_resources`). Both list
each other by then, so nobody sends the names again. `whereis_name` is
`:undefined` on x for good. With each server slowed by up to 20 ms, 35, 40
and 38 of 80 runs on 27, 28 and 29 had this, with the two resolvers that
choose one process; none of the runs without a delay had it.
`name_lost.exs` forces the order: 38, 39 and 34 of 40 runs, and 2, 2 and 6
of 80 with a delay of up to 3 ms and nothing forced.

**A, not modelled: `register_name` hangs.** Three nodes, one cut during an
exchange. A leftover `in_sync` cancels the fresh session of one side. The
process that locks for the other side has the lock of `:global` and waits
in `lock_is_set/5`, which has no time limit, for an answer that nobody
sends any more. `:global.register_name/2` on connected nodes then does not
return: 6, 11 and 15 of 40 runs (`register_hangs.exs`).

Open: in some of these runs a `new_nodes` was lost with a connection that
the prevention of overlapping partitions had closed. Whether that leaves
nodes apart for good was not decided.

The scripts for the 676 runs and for the 80 slowed ones are not in the
repository; the four named here are, with their commands and expected
output. No gate runs them.

## Step 184. A locker that never lets go, and a name that is erased

Step 183 left two things that real name servers do on three nodes out of the
model (A and C there), and had two points that nobody had looked at on real
nodes. All of it was first run on OTP 27.3.4.21, 28.5.0.11 and 29.2.1, with
the servers held in front of single messages as before. Four new scripts are
in `test/support/probes/global`.

**No global name is needed.** `no_names.exs` cuts a connection while a third
node joins, with no name registered anywhere, and then calls `sync/0` and
`register_name/2` on each node: two ways to join, three connections to cut,
four places to hold a server or none, 30 runs of each case on each release.

| of 720 runs | 27 | 28 | 29 |
|---|---|---|---|
| `register_name` does not return on two or three nodes | 46 | 78 | 81 |
| `sync/0` does not return on one or two nodes | 201 | 199 | 157 |
| of these with nobody held (180 runs) | 2 | 0 | 0 |

The two runs with nobody held are normal nodes at normal speed. So what step
183 left out for programs without names could hide a hang. The late message
is now kept without a name as well, where the code can use `:global`. The
generated module says whether it can (`GlaGlobal`, as `GlaCuts` says whether
a link can be cut).

A program that does not use `:global` cannot hang so. It can see the
connections. Real nodes had 30 sets of connections at the end (over the six
combinations of who joins and what is cut), and a random search found each
of them in the model, with the late message and also without it. The orders
of `nodeup` and `nodedown` were not all found with either in the time given
to them (40 s each), so whether one is missing without the message is open.
Keeping it for these programs costs too much. A check of step 155 in which a
cut goes through three nodes in sync (one message, no `:global`) had 49,788
states and took 16 s; with the message it was not finished after 1500 s. So
it stays out for them, and the result has it among its assumptions
(`connect_all: true`, code that can cut a link, no `:global`).

**The closing node.** `late_new_nodes.exs`: a asks b to disconnect, b does,
and a's `new_nodes` is behind that request in b's mailbox. b applied it in
60 of 60 runs on each release: `resolved` is checked against the session,
which is over, and `new_nodes` is not. The model dropped it, and does not
any more. The last case of the script holds both ends in front of `resolved`
and cuts: in the 28, 29 and 19 runs in which both were held the nodes had
not connected again after two seconds, and had once one of them went on. The
model lets them connect earlier. That allows more than real nodes do and
hides nothing: a check that looks at connections or `nodedown` messages
between the cut and the moment the servers go on can have a false alarm.
Whether the other node's locker waits for a held server was seen both ways
in step 183, and the model has the way without waiting; to wait is only to
be later, which every step of the model can be.

**A.** The smallest schedule (`stuck_locker.exs`): a and b are in sync, c
joins a, c's server is held in front of `resolved`, b - c is cut. c goes on,
lists b, and has a process connect to b and send `in_sync`. If b has
answered c's first message on the new connection by then, b ends its session
and c does not. c's locker sets the lock on b, c and the nodes c lists,
tells b's locker (`lock_set`) and waits in `lock_is_set/5`, which has no
`after`. b drops the message for its old tag. In 30 of 30 runs on each
release every `register_name` on b and c waited, and in 27 of the 30 on a as
well (in the other three a had been split off by the cut, and was free).
`sync/0` waited on c.

What ends it, 10 runs of each on each release:

| later event | register_name |
|---|---|
| nothing, 125 s (3 runs) | waits on all nodes that c listed |
| `sync/0` on each node | the same (a returns if it was split off); `sync/0` on c waits as well |
| a third connection to the other two | the same |
| the connection a - c is cut and made again | returns on a (28 of 30), waits on b and c |
| the connection b - c is cut, by either | returns on all, or the cut starts the same thing between two others |
| b stops | returns on the others |
| a stops | waits on b and c |

`global.erl` has no timer that would end it: the only ways out of
`lock_is_set/5` are the message and a request of its own server to cancel,
which comes with a nodedown of b, a removal of b, or `in_sync` from b.

There is a milder form. When `in_sync` is there before the answer, both ends
drop the session. Nobody holds a lock; `sync/0` waits on c and returns on b,
and both sides can register one name.

**C.** `erased_name.exs`: b and c are in sync, a joins c and then b, and the
answer of b (`init_connect_ack`) reaches a behind the `resolved` of a and c,
which lists b. a begins anew and removes the names of b's processes. It
tells b to cancel, and b removes the names of a's processes if that is there
before the `in_sync` of a. In every run a had lost the name, in 26 to 30 of
30 b the other one too. Nothing repairs it by itself: not 125 seconds,
`sync/0`, or another registration. The owner can register again
(`re_register_name/2`), or the connection can be cut and made. A process on
a that registers the name gets `:yes`, and the first owner is not told. A
lock that a process of b had set on a goes the same way: a's own process
gets it then, with both alive.

**In the model.** All in the definitions `Gn...` and in the cut of a link:

- `GnLateCut`: the late message is kept without a name (`GlaGlobal`); the
  closing node keeps a `new_nodes` (`GnCut` then leaves its nodedown to be
  handled).
- `sys.gn_in`, `GnInSync`: an `in_sync` on its way, only where its receiver
  does not list the sender, or loses it in the cut. In an exchange that
  nothing disturbs it changes nothing, and there is no step for it. The
  receiver drops its session (`sys.gn_quit`), or both do.
- `sys.gn_held`, `GnStuck`: the locker that waits, with its lock on the
  nodes it has. `GnLateLocks` includes it, so registrations, exchanges and
  stale registrars wait for it as for any other lock. A cut takes a node out
  of it, or ends it.
- `sys.gn_ack`, `sys.gn_cancel`, `GnErase`: an answer of a session that is
  over. Only where one of the two nodes has, or gets, a name or a lock of
  the other's processes.
- `GnQuiet`: time passes also while somebody waits for that lock.

**Compared with real nodes.** The 720 runs on each release had 22
combinations of who joins, what is cut and which calls hang. Random searches
found each of them in the model, the rarest one (a single run) after 1.2
million states. In step 96 one real run on a loaded machine had an end that
the test does not expect (`{:ok, true, false}` for the winner of a conflict).
The model had it before this step too; the test passed when it was run again.

**What it costs.** The recorder of `scripts/compare_checks.sh` on 28, full
tier, before and after. All 627 checks of the files with nodes and no names
that were there before are the same, and those of the files with `:global`
except for these. No verdict and no set of ends is different.

| check | before | after |
|---|---|---|
| `three_nodes_global_heal` | 82,531 states, 20 s | 102,773, 24 s |
| `three_nodes_global_pair_wait` | 241,764, 62 s | 430,320, 101 s |
| `shared_waits` (step 156) | 241,764, 64 s | 430,320, 107 s |
| `shared_read` (step 156) | 77,200, 19 s | 129,698, 28 s |
| seven random searches | | the same verdict, another trace |

The exhaustive check of the first new program (a cut while a node joins) was
not finished after 600 s before the change; now it finds the hang after
493,418 states (332,548 since step 186). These are states visited before the
hang is found, not all that can be reached. (This note said 78,879: that was
a run with an earlier kernel of this step and four timers instead of five,
in which the hang came while a timer was still outstanding.)

**The replay** refuses both, and says at which step. The script holds a name
server in front of the messages of a whole exchange. For A the cut is one in
which a third node takes part, which was refused before; for C the script
would have to keep one answer of a session back over the exchange of another
one. `REPRODUCED` is therefore never said of a hang that was not seen.

`test/step184_global_stuck_and_erased_test.exs` has a program for each, with
a control that passes exhaustively.

## Step 185. The order of a proper list and an improper one

Found by a review of the generated comparisons with the BEAM. `ConsLess`
in `GlaLib.inc` compares two lists cell by cell when one of them is
improper. When the proper list ran out first, what was left was `[]`
against the rest of the improper list, and `Less` sent that pair back to
`ConsLess` with the same arguments. `[] < [:a | :b]`, `[1] < [1, 2 | 3]`
and `Enum.sort([[1 | 2], []])` ran until the time limit, so the result was
inconclusive and never a wrong value. `[]` against a cell is now decided
there: `[]` is less.

`test/step185_improper_order_test.exs` runs twelve expressions on the BEAM
and in the model (2 s, fast tier). With the old file the test does not
end. `PARTS=4 scripts/check.sh`: 444 passed, 0 failed.

## Step 186. Fewer states for a cut with `:global`

Steps 183 and 184 made checks with `:global` and cuts larger. This step
looked for what of that nothing in a run can tell. It found two things,
which take 7 to 33 % of the states of the large checks. The rest of the
growth is orders that a program can see.

**Where the states come from.** Every distinct state of five checks was
printed field by field, with the kernel as step 185 left it. "Without"
says by how much the number of states falls when the field is not looked
at (1.5: a third of the states differ from another one in that field
only).

| without | `heal` | `pair_wait` | `shared_read` | stuck locker | `told`, no `:global` |
|---|---|---|---|---|---|
| states | 102,773 | 430,320 | 129,698 | 493,418 | 49,788 |
| `gn_in` | 1.21 | 1.56 | 1.33 | 2.57 | 1 |
| `gnEx` | 1.23 | 1.49 | 1.26 | 2.21 | 3.86 |
| `gnLost` | 1.29 | 1.29 | 1.32 | 1.60 | 1.03 |
| `gn` | 1.51 | 1.59 | 1.10 | 1 | 1 |
| `gnKnown` | 1.17 | 1.27 | 1.26 | 1.25 | 1.48 |
| `frame` | 1.24 | 2.34 | 1.22 | 1.21 | 1 |
| `gnLate` | 1.02 | 1.05 | 1.02 | 1.12 | 1.09 |
| `gn_ack`, `gn_cancel`, `gn_quit`, `gn_held`, each | 1.01 | 1.03 | 1.00 | 1.03 | 1 |
| all the `gn_` fields | 1.22 | 1.64 | 1.33 | 2.71 | 1 |

(The stuck locker is `cuts_the_join` of step 184 without its random
search. That step says 78,879 states for it. The kernel it left needs
493,418, with the same options.) By the step that reached a state first,
the largest are: `gn_cut` and `gn_down` in `heal`, `gn_down` in
`pair_wait` (a third of all states), `gn_cut` and `gn_write` in
`shared_read`, `gn_insync` for the stuck locker (nearly half).

**Kept: a late message that changes nothing goes last.** An `in_sync` that
is on its way (`gn_in`) and the late answers (`gn_ack`, `gn_cancel`) can
have an effect or none, and "none" was a step that could come at any
moment. The only thing that waits for such a message to be gone is
`GnQuiet`: the end of a run, and the clock with `clock: :quiet`. Whatever
can happen without the message can happen while it is there. So for every
run in which it goes early there is one with the same steps in which it
goes just before the end. The step is now possible only when nothing else
that `GnQuiet` waits for is certain to be possible (`GnNoneDue`: a
connection to be made, a report, a nodedown, a registration, a lock to be
given back, a name to be removed). Each of these is a step that can be
taken, so no run stops with a message left. (Asked of TLC with `ENABLED` in
each state of `heal`, `shared_read` and the two `erased` programs: true.)

A random search has no states to save and keeps the step at any moment.
Without that a seed gave other runs, and one of them had a trace that the
replay script cannot follow (below).

**Kept: an exchange that all have applied forgets its names.** In the phase
`"unlock"` only the two nodes and the locked ones are read. The operations,
the lists of nodes and the decisions stayed until the lock was given back,
and two exchanges that differ in them only were two states. They are
emptied with the last node that applies (`GnExDone`). The decisions stay
until then: the replay reads them while the operations are applied.

**The comparison.** If both are right, the states are the same as before
when these fields are left out of them, and so are the ends.
`test/step186_fewer_name_server_steps_test.exs` compares the two sets, for
a cut during an exchange on two nodes and for the two programs of step 184
in which a node joins two others. They are equal. Two kernels that leave
out more fail there: with messages that never go, and with the lists
emptied when the two ends have applied them and a third node has not, ends
of runs are missing.

The recorder of `scripts/compare_checks.sh` ran on 28, over the full tier of
the 50 test files with nodes and the fast tier of the other 96.
All 1,058 checks of the first and 225 of the 226 of the second have the
verdict, the property, the reason, the ends and the coverage they had, and
the same trace, step for step. The last one is a generated program, which is
another one in every run, also with one kernel. 26 checks have fewer
states, none has more. Random searches are the same runs.

| check | before | after |
|---|---|---|
| `three_nodes_global_heal` | 102,773 states, 23 s | 95,295, 22 s |
| `three_nodes_global_pair_wait` | 430,320, 104 s | 355,685, 88 s |
| `shared_waits` (step 156), the same program | 430,320 | 355,685 |
| `shared_read` (step 156) | 129,698, 28 s | 118,981, 27 s |
| the stuck locker, exhaustive (no test) | 493,418, 121 s | 332,548, 79 s |
| `global_late_ends` (step 183) | 824 | 744 |
| `global_races_told`, no `:global` | 49,788, 14 s | 47,288, 14 s |
| `global_races_before_links_third` | 150,240 | 142,740 |
| `global_races_before_watches_third` | 237,426 | 225,426 |
| the other 18 | | 0.2 to 8 % fewer |

(The times are those of TLC alone, one check at a time.)

The files with `:global` in the full tier: on 28 all pass. On
`1.21.0-rc.0-otp-29` all 296 tests pass. On `1.19.7-otp-27` 295 pass and one
failed: "both sides of a cut can have the name" (step 155), in its part on
real nodes, which does not use the kernel. The nodes gave `:yes` and `:no`,
the other of the two ends of the model, where the test wants `:yes` twice
in each of five runs. Alone the test passed five times of five.

**Controls.** An `in_sync` that never has an effect is what "none at any
moment" would come to if it were taken too far. With that kernel the first
test of step 184 fails (the registration that hangs is not found in 40,000
runs), and the exhaustive search is past depth 34 and 1.7 million states
without the deadlock that is at depth 31. A message kept only if it could
have an effect when it was sent loses that one too; the random search still
finds a longer one. The other two are in the test named above. The older
tests with `:global` hardly notice them: all 100 pass with messages that
never go, and with the lists emptied too early one fails, only because a
seed gives another run (below). That is why the test compares sets of
states.

**Tried and dropped.**

- The lock of an exchange, given back only when a step may come that reads
  it (a registration, another exchange, a cut of its connections). Nothing
  was saved: 0 of 49,788 and 0 of 102,773 states. While a process can take a
  step, that step may be a cut or a registration, and the lock has to be
  free to go before it. With an unsound rule that ignores processes, both
  this and the next one together save 1 to 6 % more.
- A row whose process is gone, removed only when something may read it:
  0.5 % of `heal`, nothing in `shared_read` and `told`.
- A report of a lost connection that changes nothing, dropped as late as
  possible: less than 1 % in four of the five and 5 % for the stuck locker
  with a rule that is not sound, so the sound one was not written.
- Throwing away an `in_sync` that can have no effect any more. It cannot be
  told: after another cut and connection it can have one. In a cut with a
  registration on a third node, which did not end after 4 million states,
  the kernel still has 2.3 states for each one that differs in more than
  these messages (3.2 before). That is what is left to gain, and it needs a
  proof that no further cut can come.

The kernel has the machinery of steps 183 and 184 in every model, and
`GlaGlobal` was complete already: where the code cannot use `:global` none
of the `gn_` fields is ever filled (`told` has one value for each).

**Programs without `:global` stay as they are.** With the late message
`told` had 2,657,966 states after eight minutes and 1.1 million of them
still to be looked at; with the two changes 2,626,051 and 1.1 million. It
takes 16 s and 49,788 states without. The assumption in the result stays.

**Seen on the way, not changed: a replay script that fails.** Of 60 seeds of
"the kill on real nodes" (step 183) with the kernel before this step, eleven
gave a script, and five of these ended with `COULD NOT REPLAY`: seeds 44, 47
and 50 because the nodes are not connected again where the trace has "the
nodes reconnect" after a cut during an exchange, seeds 37 and 56 because
"the name server of a has not handled the removal of the name". The test
takes the first seed with a script and does not see them. The script should
refuse these traces or force that connection.
(Step 187: both the model and the script were wrong.)

**After review (GPT).** The second reduction can be seen by a property
written in TLA+ that reads the name servers' own fields: `sys.gnEx.phase =
"unlock" => sys.gnEx.ops = {}` has a counterexample before this step and
passes after it. The comparison in the new test leaves these fields out on
purpose. No verdict about what an Elixir program does changed. The guide
"Scenarios and properties" now says under `props` that the fields of `sys`
that begin with `gn` are not something a property can rely on.

### Follow-up to step 186. Discarding late answers at the end

The separate search for terminal observations on a shared three-node
mesh can leave all `gn_none` steps until the end (`GlaGather` in
`outcomes.cfg`). The main search, witness traces, deadlock checks and
liveness still use the ordinary relation. In particular this does not
apply to a quiet clock. A tick there can require the messages to have
gone, and they must not be available again after it.

Here is why the **set of observations** is the same. Compare two runs
up to a state, ignoring the last step label. Require equality of every
other field except for the sets `gn_in`, `gn_ack` and `gn_cancel`, which
may contain more messages in the reduced run.

* From an ordinary run, omit each silent discard. It removes one member
  of one set, preserving inclusion. All other steps still go through.
  A delivery chooses a member that is still present. Adding the same
  elements, deleting the same elements and clearing a set all preserve
  inclusion, even when two pending messages coalesce. This includes
  removing both directions of a cut and the cancel sent by an answer.
  No other step requires absence from these sets. Their emptiness is
  read by `GnQuiet`, used only at the end and by the excluded quiet tick.
  Thus induction gives the same observation at every ordinary end.
* Conversely, each retained transition is an ordinary transition. At a
  reduced end, `Settled` rules out pending connections and `GnQuiet`
  rules out reports, nodedowns, writes, an exchange and gone names.
  Together these imply `GnNoneDue`. Discard the remaining messages one
  at a time. None of the discards changes that guard, so this finite
  suffix reaches an ordinary end. The observation can read neither
  these pending sets nor the last step label. No effectful delivery
  has been forced or suppressed.

The argument concerns finite observations only. It also preserves
reachability of a crash or bound violation before the end, since neither
test reads these three sets. It gives no equivalence of trace lengths,
numbers of visits to an end, or infinite runs.

A cancellation that erases no row and no lock is also a silent
discard. So is an answer with nothing to erase when its reverse
cancellation is already pending. The inclusion argument still works
if the cancellation is present only in the larger set. Skipping that
answer leaves the cancellation the ordinary step would have added,
and retains the original answer too. An answer that creates a new
cancellation must still be explored, even if it erases nothing locally.

These two conditions stand below an `IF` in `GnErase`. They were first
written `~GlaGather \/ ...`, and TLC makes a step of an action for each
part of a disjunction that is true. So the ordinary searches generated
some steps twice (`three_nodes_global_heal` 294,614 states instead of
294,092, `three_nodes_global_pair_wait` 1,305,019 instead of 1,296,811,
with the same distinct states). A random search then picked other runs for
some seeds: seed 50 of step 183 got another trace, and the 600 runs of
step 187 no longer met the fault of its changed kernel. With the `IF` the
counts and the runs of the seeds are again those from before the
reduction.

### Step 92. Canonicalizing a settled exchange

The separate search for ends can also forget some `in_sync` messages
left by `gn_apply` and some marks of an earlier request to disconnect.
This uses the same restrictions as `GlaGather` above. A name with a DOWN
pending stays in the table until `gn_down`. The process can still look
it up, another exchange can copy it, and `GnNodedown` has to wait for
its removal.

**When a partition has settled.** There is no `lost_connection` report
or `remove_connection` request in flight, and every remaining nodedown
is quiet (its ordered pair belongs to `gnRemoving`). A quiet nodedown
removes its own mark and sends no report. Only a report can generate
a request, and only a request can cut a link on behalf of the protocol.
So the condition is preserved until the program cuts a link. A node stop
clears the exchange and the pending messages together.

**Which fields can differ.** For an `in_sync` from x to y, `GnInSync`
can change a session only if y considers the connection to x fresh
and does not list x. On a live link that is no longer fresh, no step
can make it fresh again without a cut. A known peer with no pending
nodedown cannot be forgotten without a cut either. Thus a message
satisfying either condition can be discarded. Keep the others, including
a message to a disconnected peer that might become fresh upon connection.
A removal mark without a pending nodedown has no reader until a cut.

**Equivalence.** Relate each packed state to the ordinary one by ignoring
only those permanently inactive messages and marks and the retry bit.
Every other enabled step reads the same data. The two sides can perform
it with the same choices, and inserting a new message into both sets
preserves the relation. A silent discard on the ordinary side can be
omitted as above. Conversely the packed state has no extra effectful
step, and any omitted messages can be discarded at an ordinary end.
Induction preserves the set of finite terminal observations, including
runs with a later name conflict. If the program can actually disconnect
again after packing, the first such step is reachable on both sides.
It trips the retry in `Disconnect`. The checker discards the entire
partial collection and restarts from the initial state with neither
reduction. A stopped retry supplies no terminal set.

### Step 92. A cut during conflict resolution

In the three-node Highlander check a stale registration can reconnect
the nodes. A conflict resolver can run before the partition report has
arrived. It uses a seventh spawn slot in addition to the two trees.

When the exchange ends, `global:cancel_locker` kills the resolver and
the session loses its tag. The callback for a local owner runs in that
process. The model queues the kill for its pid, so the callback can still
take steps before it dies. Its answer cannot decide a new exchange, even
one with the same name and nodes.

For an owner on a third node, `exchange_names` calls `resolve_it` by RPC.
A cut of the exchange link discards the answer but leaves the RPC worker
running. A cut between the caller and the worker instead gives the
`badrpc` branch, which takes the other side's name. Losing the third link
alone does neither. The model starts the callback in one step and does
not model the RPC request and reply as separate packets. Replay refuses
a trace that depends on a cancelled callback or a discarded answer.

## Step 187. Who connects the nodes again after a cut in an exchange

Step 186 left open why five of the eleven replay scripts of "the kill on
real nodes" (step 183) ended with `COULD NOT REPLAY`. Two faults were in the
model and three in the script.

**What was seen.** Each of the eleven scripts was run 20 times on 28 (seeds
9, 13 and the five below; the other four once). Seeds 44, 47 and 50 failed
every time, 37 in 17 runs and 56 in 14.

**What real nodes do.** `test/support/probes/global/reconnect_held.exs` cuts
the connection of a and c when both name servers have the last message of
the other (`resolved`) in front of them, and holds the servers there. b is
connected to a. 30 runs of each case on 27.3.4.21, 28.5.0.11 and 29.2.1:

| held | then | a and c connected | OTP 27 / 28 / 29 |
|---|---|---|---|
| both | nothing, 2 s | no | 30 / 30 / 30 |
| both | a send, or `Node.connect/1` | yes | 30 / 30 / 30 each |
| both | `whereis_name`, or `register_name` | no (the call waits) | 30 / 30 / 30 each |
| c | a goes on, a's locker had asked c | yes; a and b exchange no names while c is held | 30 / 30 / 30 |
| c | a goes on, only c's locker had asked | no; a and b exchange names | 30 / 30 / 30 |
| c | a goes on, as it comes | yes | 28 / 28 / 28 |
| a | c goes on, whoever had asked | yes | 30 / 30 / 30 each |

The reason is in `global.erl`. The process that exchanges names (the
"locker") has its locks by then and waits until its own server tells it
that the exchange is over: when it applies `resolved`, or handles the
`nodedown`. Only then it asks the nodes to delete the lock, the greatest
name last, and that request connects. It asks the other node only if it had
asked it for the lock. Mostly both lockers had, since both have the same
timer of 200 ms; at least one had. Until that request is answered the locker
does nothing else.

**The model, 1: connected too early (seeds 47 and 50).** `CutLink` put the
connection into `sys.connecting` in the step of the cut, so the nodes could
connect while neither server had been told. Now `sys.gn_dial` has the ends
that have not been told, and `GnLockerConnects` is possible when one has.
When both have, the connection is certain, as before.

**The model, 2: a locker in two exchanges (seed 44).** The trace has a
connected by its locker, and a and b exchange names while c has still its
`nodedown` in front of that locker's request. On real nodes a and b wait (0
of 90 runs did it). `sys.gn_busy` has such lockers: they begin no exchange,
and the lock on the greatest node stays. The other way round, a locker that
has exchanged names with a third node had not asked, so it is not the one
that connects (`GnNotIts`).

One case remains in which the nodes connect before either server is done: a
locker that was still asking for its locks when the connection went. The
step that begins an exchange has both locks in the model, so that is a run
in which the exchange had not come so far, and nobody has the last message
(`"gn_early"`). The replay refuses it, with that reason.

**The script, 1: who asks (seed 44).** The script let both lockers run at once.
Now one begins, and the other goes on when it has been told of the lock, and
does not ask. Which one is read off the trace (`asks` in
`GlaPlus.Replay.NameServers`): the one that connects, or the one that has no
other exchange before.

**The script, 2: a locker that goes on (seeds 37 and 56).** The traces are
possible. After its last request the locker of c began the next exchange at
once and had a's lock before the script's `unregister_name`, which then
waited for ever. The script looked every few milliseconds whether a locker
was done, and stopped it then: mostly too late. Now a trace of the locker's
own calls stops it at its last request (`GlaReplay.Locker`), and the script
waits for that, with a bound. That removed the special cases for a locker
that had already begun.

**The script, 3: a kill inside one node.** The new model gives other traces
for the same seeds, and four of them (19, 35, 44, 47) have a resolver that
runs on the node of the process it kills. The trace has the kill arrive some
steps later, and nothing can hold it on the node. The script now has the
process end in the step of the resolver, if every step in between is one
that cannot tell, and keeps the news of it from the name servers of other
nodes, or has it in front of the names, as the trace has it. Otherwise the
trace is refused with that reason.

**Seeds 1 to 60**, all counterexamples before and after:

| seed | before | after, runs with `REPRODUCED` on 28 |
|---|---|---|
| 9, 13, 17, 29, 38 | script, `REPRODUCED` | script, 30 of 30 each |
| 25 | script, `REPRODUCED` | refused: a name changes during an exchange |
| 37 | script, 3 of 20 | script, 30 of 30 |
| 44, 47 | script, 0 of 20 each | script, 30 of 30 each |
| 50 | script, 0 of 20 | refused: both ends list a third node |
| 56 | script, 6 of 20 | script, 30 of 30 |
| 15, 19, 35 | refused | script, 30 of 30 each |
| the other 48 | refused | refused |

On 27.3.4.21 and 29.2.1 the same twelve seeds give a script, and each was
reproduced in 10 of 10 runs. The test now runs all twelve and wants
`REPRODUCED` of each, and the two refusals with their reasons (about 30 s).

**Controls.** A program does not see the order as such, so
`test/step187_global_reconnect_test.exs` checks an invariant of the kernel's
state: exhaustively for two nodes, in random runs for three. It holds, and
with a kernel without the rule TLC finds the state that must not be, for each
of the two. The counterexamples of step 183 are still found.

**The comparison.** `scripts/compare_checks.sh` ran on 28 over the full tier
of 14 test files with nodes (83, 88, 89, 91, 96, 99, 117, 130, 147, 155, 156,
171, 184, 186), 241 checks. Without the two new fields where they are empty,
and without the names of temporary files, 239 are the same in verdict, ends,
coverage, counts of states and trace. `fewer_steps_cut` has 788 states for
744: it has the cut during an exchange, and the order in which the servers
are told is now in the state. `global_sessions_stuck`, a random search,
finds the same deadlock in another run (53 states for 46). The two kept
reductions of step 186 still give equal sets of states.

**What the model still has too much of.** Where a cut finds no last message
of the exchange on its way, or takes the connection to a third node, or
comes a second time while such a message is kept, the nodes can connect in
the next step as before. That was not compared with real nodes. A kill by a
resolver is a signal from the winner's node in the model, also if the
resolver runs on the loser's node: a cut between the two can lose it there,
and not on real nodes. No trace of the 60 seeds has that.

**A control for step 155.** "both sides of a cut can have the name" takes any
end of the model from its five runs on real nodes, so all five could miss
the one with `:yes` on both. Three more runs now keep the lockers of both
nodes suspended until both have registered, and want exactly that end: 60 of
60 over the three OTP versions, half a second each.

## Step 188. Where the resolver runs, and the last early connections

The two points that step 187 left open. This is the last step on the
exchange of names: what is still different is listed at the end.

### The resolver

**What OTP does** (`global.erl`, the same in the three releases). Both ends
start a process for the conflicts, but only the one on the smaller node
decides. It has two pids for the name, its own node's and the other node's,
and calls `global:resolve_it` with `rpc:call` on the node of the first.
There the resolver runs, and the default one does `exit(Max, kill)` there.
The process on the smaller node wins. The smaller node waits for the answer
before it tells anyone what to apply. If the call fails, the other node's
process is taken and nobody is killed.

So the kill is local where the smaller node's process loses (each node has
the other's process), and what can be lost with a connection is then the
call. In the other cases it goes from the winner's node to the loser's.

`test/support/probes/global/resolver_node.exs`, 30 runs of each case on
27.3.4.21, 28.5.0.11 and 29.2.1 (a < b < c, a1 is a process on a):

| case | resolver ran on | after it | OTP 27 / 28 / 29 |
|---|---|---|---|
| a has a1, c has c1; cut when it is done | a | c1 killed | 30 / 30 / 30 |
| the same, the kill is lost with the connection | a | both live, each node keeps its own | 30 / 30 / 30 |
| a has c1, c has a1; cut when it is done | c | c1 killed | 30 / 30 / 30 |
| the same, the call is lost with the connection | nowhere | both live, a's answer is stale | 30 / 30 / 30 |
| a has c1, b has b1, b - c not connected | c | c1 killed | 30 / 30 / 30 |
| the same, the call is lost with a - c | nowhere, then b | both live; c1 killed after the nodes meet again | 30 / 30 / 30 |

**What the model had.** Step 187 says that a cut can lose a kill that is
local on real nodes. That is not so: the kill was never lost in a cut. The
faults were two others.

- *An end too many.* The smaller node could have the result while the kill
  was still on its way on the loser's own node. In "crossed"
  (`test/fixtures/global_resolver_node.ex`) carol then answers after a has
  given its caller the other owner: a counterexample that real nodes do not
  have.
- *An end too few.* A kill between two nodes could not be lost with the
  connection, so "seen" passed, while on real nodes both processes live.

**Now** the kill is sent from the node of the resolver, no end applies the
names before the smaller node has its answer (`GnCalled`), and a cut can lose
the kill, or the call (`GnKillOver`), unless the node that closes the
connection sent it.

| program | before | after |
|---|---|---|
| crossed | counterexample (`no_answer`) | passes, 507 states, exhaustive |
| seen | passes, 1304 states, exhaustive | counterexample (`is_killed`) |

"seen" gets no replay script (a timer with too many steps before it); the
second case of the probe is that end on real nodes.

### The early connections

`test/support/probes/global/early_connection.exs`, 30 runs of each case on
each release. "Held" is a name server in front of one message:

| the cut | connected while held (2 s) | OTP 27 / 28 / 29 |
|---|---|---|
| no last message: both held in front of `lock_is_set`, or of `exchange_ops` with one or two names | no; yes when a goes on | 30 / 30 / 30 each |
| no last message: a's locker still asks c for its lock | yes | 30 / 30 / 30 |
| to a third node: both ends held in front of `exchange_ops` | no; no when the partner goes on; yes when both have | 30 / 30 / 30, for either end |
| to a third node: the partner has applied, the end is held | no; yes when it goes on | 30 / 30 / 30, for either end |
| to a third node: the locker still asks the partner | yes, when the partner has answered | 30 / 30 / 30 |
| a second one, both held in front of `resolved` | no | 30 / 30 / 30 |
| a second one, a has gone on, c is held | no; yes when c goes on | 30 / 30 / 30, for each of four ways to begin |

So the early connection is real only while a locker still asks for its locks.
The model begins an exchange with both locks taken, so a state in which
nobody has decided or applied anything stands for that too, and keeps it. In
the others it is gone, with three new kinds of entries in `sys.gn_dial`:
`"gn_set"` (a conflict was decided), `"gn_third"` (the connection to a third
node) and `"gn_again"` (a second cut). No check stops as unsupported for it.

### Tests

`test/step188_global_resolver_node_test.exs`, five tests, 31 s in the full
tier and 7 s in the fast one. Each of them runs once more with a kernel
without the rule, and TLC then finds the opposite. The connections are
checked as invariants, as in step 187: a program does not see the order as
such.

The seeds 1 to 60 of step 183 are all still counterexamples. Eleven become a script (9, 13, 15, 17, 29, 35, 37, 38, 44, 47
and 56), and each was `REPRODUCED` on the three releases, one run each. Seed
19 had a script and now has a trace that is refused (a name changes during an
exchange), so it left the list of that test.

### The comparison

`GlaPlus.CheckRecorder` recorded every check of the 67 older test files with
nodes, full tier, on 28, before and after: 1096 checks. The names of
temporary files and the numbers in generated names were made equal.

- The 973 checks of 59 files are the same in verdict, ends, coverage,
  counts of states and trace. They include all those without `:global`.
- In the eight files on `:global` and on three nodes no verdict and no set of
  ends differs, and no check stops that did not.
- Nine exhaustive checks have 2 to 12 % more states: `global_races_told`,
  `global_races_before_exits_third`, `..._links_third` and
  `..._watches_third`, `three_nodes_global_heal`,
  `three_nodes_global_pair_wait`, `shared_waits`, `shared_kept_late` and
  `shared_read`. The state now has that the connection to a third node is
  still to be made again (`"gn_third"`): without that rule five of them were
  run and have exactly the old counts.
- Random searches: `global_sessions_stuck` finds the same deadlock in
  another run (29 states for 53), and of the 14 seeds of `global_late_three`
  that were recorded 19 and 47 find the same violation in another run.

### What is still different from real nodes

- After a cut in which the kill or the call was lost, the model always
  connects the two nodes again. With an earlier version of the probe, which
  let them connect at once, they stayed apart in 25 of 90 runs (6, 9 and 10
  on 27, 28 and 29): the request to delete the lock was lost too.
- A call that is lost where the resolver runs on a third node, with the
  smaller node's process as the winner: real nodes take the other node's
  process, the model keeps the decision. The same holds for the messages of
  `random_notify_name` and `notify_all_name`.
- After two cuts with one server held, two real name servers can begin their
  session anew for each other's messages without an end. In the last
  four variants of the probe both were busy at each look three and four
  seconds later in 350 of 360 runs (116, 115 and 119 of 120), and at one of
  the looks at least in the others. The model has no such run.
- While nobody has decided or applied anything, the model has the early
  connection also where both lockers have their locks.

## Validation before beta.3

On the candidate `21c3308` (step 188, the report fixes and the version),
with the three pairs 1.19.7 on OTP 27.3.4.21, 1.20.5 on OTP 28.5.0.11 and
1.21.0-rc.0 on OTP 29.2.1.

- `scripts/matrix.sh`: 1,815, 1,816 and 1,816 passed, none failed, in
  2,523, 1,280 and 1,269 s. The first pair ran while other tests used the
  machine. In that first run the pair on OTP 28 had one failure, in
  `test/step155_global_races_test.exs:334` ("a replacement that comes too
  late takes the old name away"): real nodes gave `{true, []}` where the
  test expects `{true, [:none, :left]}`. Alone on a quiet machine the test
  passed 12 times of 12, and the pairs on OTP 28 and 29 were run again
  with nothing else running; the numbers above are of those runs.
- `scripts/check.sh` with dialyzer: 470 passed, none failed.
- Replay with `GLA_REPLAY_RUNS=20`, one `mix test` per file: the ten
  replay files of docs/RELEASE.md and `test/step131_kernel_review_test.exs`
  on OTP 28, 193 tests; the name-server and timer files
  (steps 156, 171 and 176) on OTP 27 and 29, 32 tests each. No test
  failed. As one process per pair the files do not finish in 50 minutes:
  step 156 alone takes 8,500 to 8,800 s and step 174 5,300 s.
- `mix docs --warnings-as-errors` and `mix hex.build`; the unpacked
  package as a path dependency of a new project ran three examples
  with the verdicts their files state.

Not checked here: the install as a git dependency, which needs the
tag, `scripts/slow.sh --gla`, which runs nothing at present, and
`scripts/fuzz.sh` at full size, which is not a gate.

The checklist's replay step does not have `test/step183_global_late_apply_test.exs`,
which replays the cuts on three nodes with global names: it ran once on
each pair in the matrix and not twenty times.

The failure of step 155 was not the load. On real nodes the new owner is
there 200 ms after the nodeup, or 490 ms after it when the request came
late (25 runs on 28). The fixture looked 150 times with a sleep of 1 ms,
which on a fast machine is over before the 490 ms: no change seen. In 2 of
the 25 runs the registrar was not stopped in time and the name had gone
before the cut. The fixture now looks for a second, and the test leaves a
run of the second kind out, as it leaves out the late ones (15 of 15
after).

## Step 191. `spawn_opt` with a tagged monitor

`:erlang.spawn_opt(fun, monitor: [tag: T])` starts a process and monitors
it in one operation, as `spawn_monitor` does. The message of the monitor
has `T` where `:DOWN` is: `{T, ref, :process, pid, reason}`.
`Kernel.ParallelCompiler` starts its loader so.

The model has this now, for `:erlang.spawn_opt/2,4` and
`Process.spawn/2,4`, with `link` too. The monitor is the one that
`monitor(:process, pid, tag: T)` makes, and it is there in the same step as
the process. `monitor: []` is `monitor`. The compiler reads the options from
the call and hands the kernel the mode `{:tag, T}` or `{:tag, T, :link}`.
`campaigns/parallel_compiler/tagged_monitor.exs` passes, exhaustively, with
8 states.

What stops the check as unsupported:

- `monitor: [alias: _]` and every other option of a monitor. The message
  names the option.
- A list of monitor options that is not written out in the call
  (`monitor: opts`). The message says so.
- The whole list of options as a value with a `{:monitor, _}` in it. The
  message is the general one, "spawn_opt with options other than link and
  monitor".
- `tag` or `monitor` given twice. On the BEAM the last one counts.

`test/step191_tagged_spawn_monitor_test.exs` runs ten programs in the model
and 300 times each on the BEAM (OTP 28.5.0.11). Seven have one outcome in
the model, which is the only one of the BEAM. For the two that give the
monitor up, the child can end before that or after it: the model has both
outcomes, and the BEAM showed no other. The tenth expects `:DOWN` and has a
counterexample.

Nothing changes without the option: `scripts/compare_checks.sh` against
`3c5b79e`, on its default list, has 104 checks and 0 different.

`test/step189_reports_test.exs` expects that this very option
(`monitor: [tag: :mine]`) is unsupported. That case fails since this step.

## The batch after beta.3: validation

On `221a06e` (GPT's `codex/optimizations`, steps 190 and 191, the fix of
step 155's window), with the three pairs as before.

- `scripts/compare_checks.sh`, full tier, `codex/optimizations` against
  `main` before it: 604 checks, the same in verdict, ends, coverage, counts
  of states and trace once the names of temporary directories in 36
  generated programs are made equal. TLC took 1,695 s before and 1,159 s
  after, over all of them.
- `scripts/check.sh`: 476 passed, none failed.
- Replay with `GLA_REPLAY_SOURCE=1 GLA_REPLAY_RUNS=20`, one `mix test` per
  file: the ten files of the checklist and step 183 on OTP 28, 188 tests;
  steps 156, 171, 176 and 183 on OTP 27 and 29, 39 tests each. No test
  failed. The step took an hour and a half, where it took five on the
  candidate of beta.3; step 156 on OTP 28 took 3,136 s for 8,710 s.
- `scripts/matrix.sh`: 1,858, 1,859 and 1,859 passed, none failed, in
  1,142, 1,212 and 1,209 s.

Step 191's programs ran on the BEAM of OTP 28 only.

## Step 192. `eventually:`, the first property of whole runs

`eventually: [{Mod, :fun}]` asks that a predicate of the view is true at some
state of every fair run, also of one that never ends. It is the first part of
`docs/design/FAIRNESS.md`, where the reasons are. `leads_to:` and
`Laws.answered/1` are not done.

What was found on the way:

- **The VIEW makes the check wrong.** TLC keeps one step between two states of
  its graph. Two processes that turn a bit over for ever lead to the same
  view, one of them seems never to go on, no run is fair, and the check
  passes: 10 of 10 fingerprints with the VIEW, none without. A check with
  `eventually:` has `last` in its states.
- **`WF_vars(A)` does not end for much code.** TLC works out `ENABLED` without
  keeping the values of `LET`. The program with `:global.trans` of step 96 did
  not end in 60 s for that one condition. The kernel has a predicate
  `GlaCanRun(p)` in place of `ENABLED` of a process's step. It was compared
  with `ENABLED` in the states of 85 checks of 21 test files, with 12 s for
  each run of TLC, before the exception for a cut was added: no state differed
  among those reached. Some of the runs did not end in that time. The test
  file compares the two on seven small programs, to the end.
- A pass with a budget of timers or of call timeouts used up says that it is
  not exhaustive; if no run made the predicate true, the check is
  inconclusive.

What it costs. TLC with one worker, wall time and the largest
resident memory of the JVM (which takes some 400 MB for the smallest check):

| program | states, plain | with `eventually:` | time | memory |
|---|---|---|---|---|
| server, three callers, ticker | 470 | 1,297 | 1.5 s, 2.8 s | 421 MB, 850 MB |
| step 96, `ring` | 56 | 121 | 1.3 s, 1.5 s | 407 MB, 426 MB |
| step 96, `apart` | 261 | 655 | 1.4 s, 2.1 s | 414 MB, 573 MB |
| step 96, `global_owner`, `global_lookup` | 192 | 473 | 1.4 s, 2.1 s | 417 MB, 577 MB |
| step 96, `global_trans`, `global_try` | 588 | 1,771 | 1.7 s, 4.2 s | 459 MB, 881 MB |
| step 96, `pg` | 146,464 | 346,883 and 59,030 to go | 44.8 s, stopped at 900 s | 3.2 GB, 3.2 GB |

`last` in the states is most of the growth. With the VIEW, and the wrong
answer it can give, the same checks had 470, 56, 261, 192 and 588 states:
2.8, 2.2, 2.5, 2.5 and 3.0 times fewer.

The last row did not finish in 15 minutes (other checks ran beside it): more
than twenty times slower than the plain check. So `eventually:` is for small
scenarios, some thousand states.

The program `breaker_heals` of step 96 has a counterexample: its client can
wait for ever before its `Node.disconnect/1`, since a cut is not certain.
The same is to be expected wherever the predicate needs a cut to happen.

`scripts/compare_checks.sh` against `18e41a3`, on its default list: 104
checks, 0 different.
## Step 193: `:maps.from_keys/2`, and `spawn_opt` with a function of any arity

`:maps.from_keys/2` (and `Map.from_keys/2`) is an operator of the model like
`:maps.from_list/1`. `campaigns/dynamic_supervisor` no longer stubs it on
Elixir 1.21: `stop_noproc`, `term_report` and `term_unlinked` have the same
verdicts and numbers of states as with the stub.

A function that takes one argument, handed to a spawn. The new process calls
it with none and ends with `{{:badarity, _}, _}`; "badarg" is raised in the
caller, and there is no process then. Observed on OTP 27.3.4.21, 28.5.0.11
and 29.2.1:

| Call | OTP 27 and 28 | OTP 29 |
|---|---|---|
| `spawn/1`, `spawn_opt(f, [])` | a pid | the same |
| `spawn_link/1` | a pid; the link reports `badarity` | `badarg` |
| `spawn_monitor/1` | `badarg` | `badarg` |
| `spawn_opt(f, [:link])` | a pid; the link reports `badarity` | the same |
| `spawn_opt(f, [:monitor])`, `[monitor: []]` | `{pid, ref}`; `:DOWN` with `badarity` | the same |
| `spawn_opt(f, [monitor: [tag: :t]])` | `{pid, ref}`; `:t` with `badarity` | the same |

The model took `spawn_opt(f, [:monitor])` for `spawn_monitor/1` and
`spawn_opt(f, [:link])` for `spawn_link/1`. So the first was a `badarg` on
every release and the second on OTP 29. Both are right now; the other rows
were right before, and so is `[:link]` together with a monitor.

A list of options that is a value and has `{:monitor, _}` in it still stops
the check. The message now adds that the options of a monitor have to be
written out in the call. The text is the same for any other option the model
does not have, because the model does not look at which one it is.

`test/step193_small_gaps_test.exs` compares the programs with the BEAM, 300
runs each.

## Steps 192 and 193 and three campaign branches: validation

On `6636e3b` (`eventually:`, the small gaps of step 193, GPT's release
profile, campaigns and compiler loading): `scripts/matrix.sh` gave 1,885,
1,886 and 1,886 passed, none failed, in 1,121, 1,139 and 1,382 s, with four
agents working beside it. `scripts/check.sh` on the same tree: 503 passed.
The default list of `scripts/compare_checks.sh` against the tree before
step 192: 104 checks, none different.
## Step 194: state enter calls, the idle timeout, casts, the last reply of a gen_statem, and the flush of `demonitor/2`

Five entries of a review of the kernel and one finding of another reviewer.
Every program in `test/step194_behaviour_fixes_test.exs` runs on the BEAM too.

**The time `update` in a state enter call.** gen_statem puts the timeout
actions of a callback and those of the state enter call that follows into one
list, and handles the list after the enter call, against the timers from
before the transition. The model started the callback's timeouts first. So
`{:timeout, :update, :y}` in the enter call changed the timeout the callback
had just asked for, and the event came at that timeout's time. On the BEAM no
such timeout runs yet and the event comes at once. With a timer that was
running before, the BEAM keeps its time and gives it the new content, also
when the callback had given it a new time or cancelled it. Now the callback's
timeouts wait in the frame of the enter call (`gla_acts`), and are resolved
with those of the enter call. This is done only where the generated code has
the atom `update` (`GlaSmUpdates`), so that the states of other programs stay
as they were. A program that makes the atom while it runs, and returns it from
an enter call, stops the check as unsupported.

**`{:postpone, false}` in the enter call after `repeat_state`.** It takes back
the `:postpone` of the callback, as it does after `next_state`. The model kept
the event, and delivered it again in the next state. The frame of the enter
call now says where the event is among the postponed ones (a negative
`posted`).

**`:sys.get_state` and the idle timeout of a GenServer.** An integer timeout is
the time of the `receive` in gen_server's loop. After a request of `sys` the
loop starts again with the whole time. The model left the timer as it was.
With a clock it now starts the time again. `{:timeout, Time, Message}` of
OTP 28 is a timer of its own, which goes on; the model had that right.
Without a clock nothing changes.

**A cast to something that is no server.** `GenServer.cast/2`,
`:gen_server.cast/2` and `:gen_statem.cast/2` raise `FunctionClauseError`
unless they get a pid, an atom, two atoms in a tuple, `{:global, name}` or
`{:via, module, name}`. The model returned `:ok`, for `{:ok, pid}` among
others. The other way round, a cast to a `:via` name of a `Registry` that is
not there is `:ok` on the BEAM (cast catches the error); the model raised
`ArgumentError`.

**The reply of `{:stop_and_reply, ...}` to another node.** Without
`terminate/3` the process is dead in the step that sends the reply, and the
model then left out the signals of that step. The reply is on its way now, as
with `terminate/3`. The same goes for the replies that come before a bad
action.

**The flush of `demonitor/2`.** On OTP 27.3.4.21, 28.5.0.11 and 29.2.1, for a
monitor with a tag (from `spawn_opt` or `:erlang.monitor/3`) and without one:

| The monitor | What `:flush` removes |
|---|---|
| is there (`:info` says `true`) | nothing |
| has fired, or never was one | the first message `{_, ref, _, _, _}`, whatever its first element is |

The model removed every message with the monitor's own tag, and did so with an
active monitor too. It differed only for a program that sends such tuples
itself. It now does what the table says.
## Step 197: the compiler's and the tools' entries of a review

Entries A2, A5, A13, C1 to C7, D1 and E10 of the review of 0.1.0-beta.3.
Each was run before the change and showed what the review says. The test
file is `test/step197_tool_fixes_test.exs`; it runs the programs on the
BEAM too, and the sends on real nodes.

- **A receive clause whose pattern has no translation (A2).**
  `{:pkt, <<1::1, _::bitstring>>}` with the message `{:pkt, <<0xFF, 1>>}`
  matches on the BEAM. The model took "cannot say" for "does not match" and
  passed with the `after` branch. The check now stops as unsupported, with
  the place of the receive and the pattern. It stops for every message that
  gets as far as that clause, also one that is no `{:pkt, _}`, as `case`
  does. An error of the program's own in a guard is still no match.
- **`:noconnect` of `Process.send/3` and `:erlang.send/3` (A5).** Without a
  link real nodes return `:noconnect`, send nothing and make no link. The
  model returned `:ok`, made the link and delivered. The kernel now has the
  flag (`gla_nc`, `GlaNoLink`), for a pid, an alias and `{name, node}`. A link
  that is being set up takes the message, as in `erts_dsig_prepare` of
  `dist.c`. On one node, and where the options are written out without
  `:noconnect`, the send is the one it was. `:nosuspend` is never returned:
  the model has no busy connection.
- **Atoms outside ASCII (A13).** With `LC_ALL=C` Java read and wrote every
  such character as `?`, so `:é` and `:ü` were one atom and a check could
  pass. The JVM is always given UTF-8 for files and output. `GLA_JAVA_OPTS`
  comes after it and can still change it. A result that `--cache` stored
  before is not used again: the key has the digest of the compiled
  `GlaPlus.TLC`, which has changed.
- **The JVM after its caller (C1).** A small `sh` process beside the JVM
  waits for the end of its input, which comes when the port closes, and
  kills the JVM. That is when the caller is killed and when the VM ends. It
  is also when TLC has written its last line: the JVM used to be left to end
  by itself. Not on Windows, where the JVM is started as before.
- **`--diagnose` (C2).** The property was evaluated for the next state inside
  the action. It is asked of the current state now, and once more at the
  end. `examples/cancel/event_after_cancel.exs` gets its comparison within
  the 15 s it did not finish in before.
- **Replay scripts (C3)** have strings of any length.
- **`GLA_TLA2TOOLS` (C4)**, and `GLA_JAVA`, can be relative to the directory
  the check is started in.
- **Exit status 3 of `mix gla.check` (C5)**: a check could not be run (wrong
  options, a project that does not compile, a missing or invalid scenario,
  any other exception). It was 1, the status of a counterexample. After a
  counterexample in a scenario before it the status is still 1.
- **Names of processes (C6).** `pc`, `type`, `content`, `attempt` and the
  other names of parameters and bound variables that the generated modules
  have are refused with the message that `self` had, and so are names of `gla`
  and an upper-case letter or a digit. TLC used to stop with
  "Multiply-defined symbol".
- **A caller that traps exits (C7)** has no `{:EXIT, _, :normal}` of the port,
  of `System.cmd/3` or of Elixir's compiler in its mailbox afterwards.
- **Functions that call each other (D1).** The question whether a function
  reaches an effect visits every function once; it walked every path. The
  same for the question whether it calls a closure. N functions without
  effects with three calls each, translation in seconds:

  | N | 12 | 18 | 20 | 22 | 24 | 40 |
  |---|---|---|---|---|---|---|
  | before | 0.19 | 0.75 | 1.4 | 4.2 | 14.5 | more than 30 |
  | after | 0.16 | 0.11 | 0.14 | 0.12 | 0.16 | 0.18 |

  The generated modules of 65 scenarios in `examples/`, `scenarios/` and
  `campaigns/` were compared as text. Apart from the numbers in names and the
  changes of this step (A2, `inspect`), 55 are the same. The other ten use
  the model of `Task.async_stream` and differ by its `$ancestors`.
- **`$ancestors` in a task of `Task.async_stream` (E10)** has the process that
  starts the tasks, as on the BEAM. It was empty.
- **`inspect/1` of a struct** gave `%{__struct__: Range, first: 1, ...}`, which
  is never what the BEAM prints. It stops the check as unsupported, also for
  a struct inside another term.
- **An improper list in the arguments of a process** was a
  `FunctionClauseError` in `GlaPlus.Emit`. The model has improper lists, so
  it is an argument like any other now.
- `campaigns/stdlib_spike/run.sh` takes the repository's `deps`.

`scripts/compare_checks.sh` against `326aac4`: 104 checks, 2 different
(`three_nodes_global_calls`, `three_nodes_global_pair_false_true`). Both
have the model of `Task.async_stream` in their module, and only the numbers
in generated names moved (`S1724` is `S1728`); verdicts, traces and counts
are the same.
## Step 195: ETS and the term library, from the review of 2026-12-26

Each entry was run in the model and on the BEAM (OTP 27.3.4.21, 28.5.0.11 and
29.2.1) before the change, and is compared with the BEAM by
`test/step195_ets_fixes_test.exs`.

**What is a use of a shared table (A1).** With `shared_ets: true` a step ends
where a table that others can see was used. `:ets.info/1,2`, the creation of
a named table and a use that fails (`lookup_element` of a key that is not
there) were not counted. So "ask, then act" was one step, and a pass missed
the run in which two processes ask before either acts. The BEAM has that run
for a limiter that reads `info(t, :size)`, for "create the table unless it is
there", and for a key that is taken in the `rescue` of a failed
`lookup_element`. All of these count now, and so do deleting a private named
table (the name is free again) and `setopts` that opens a private table. A
process that polls `:ets.info(t) == :undefined` was one endless step; now it
is a cycle of states, and the check ends. Where a use fails and a function
further up catches the error, the handler is a step of its own (`Settle`), as
it was for a `try` in the same function. The owner's writes of a private
table are still no uses, so its size, read by another process with `info`,
stops the check as unsupported.

**Match specifications (A14, E1).** The BEAM compiles a specification before
it looks at a row. A tuple in a guard or a body must be `{{...}}`,
`{:const, X}` or a call of a function that specifications have, with the
right number of arguments; a key of a map in the head can be no variable and
no `:_`. Anything else is `badarg`, also with an empty table. The model
evaluated the specification row by row. It checks it first now. Which
functions there are is asked of the BEAM that translates the program: OTP 29
has `is_integer/3`, for example. In a body, a call that fails has the value
`:EXIT` where it stands, `{1, :EXIT}`; the model made the whole result
`:EXIT`. In a guard it fails the guard, as before.

**`:ets.select/1` (A15).** The continuation held the results that were left.
For an ordered_set it holds the last key now, and the next batch is what the
table has after that key, as on the BEAM. For the other types the BEAM goes
on in its own order of the rows. The check stops as unsupported when the rows
that are still to come are not the same as at the batch before. It goes on
when only rows that were handed out are gone, or rows that the specification
does not take have come.

**The process dictionary (A16).** `Process.get/1,2`, `put/2` and `delete/1`
turn a stored `:undefined` into `nil` or the default. The model did so only
for a key that is not there.

**`:lists` with effects (A17).** `:lists.foreach/2`, `foldl/3` and `map/2`
with a function that has effects went over a map or a range like `Enum`. They
raise `function_clause` (`foreach`) or `{:case_clause, term}` now. An improper
list stops the check.

**Small differences.** `update_counter/4` refuses a default that is no tuple
even when the key is there (E2); a tuple without the key's position is
refused then on OTP 29 only, and the model does what the running OTP does.
`setopts/2` takes `{:protection, _}` (E3). `update_element/3` without the key
is `false` whatever the update is (E4). `info` of something that is no table
identifier is `badarg` (E5). `String.replace` with a function of another
arity than one is a `function_clause` (E6).

**Left (E7).** `Regex.run(~r/(|(?=b)){0}/, "x")` is `nil` on OTP 28 and 29 and
`[""]` on OTP 27; the model has `[""]`. The neighbours of that expression,
`(|a){0}` and `((?=b)){0}`, are `[""]` on every release, so it is a property
of one version of PCRE2 and not a rule to copy.

**Speed (D2, D3).** A pattern with `::utf8` segments named the offset of a
segment twice in that of the next one. The offset is the argument of an
operator now, `GlaUtf8End`, which names it once. More than eight keys are
sorted by merging, and a row is put into a table of ordered keys by a binary
search. The results are the same. Whole checks on a loaded machine, with
about 1.3 s for an empty one:

| program | before | after |
|---|---|---|
| 8, 12, 16 `::utf8` segments | 1.3, 1.4, 4.3 s | 1.3, 1.3, 1.4 s |
| 20 x `Map.keys`, 50, 100, 150 tuple keys | 2.4, 5.6, 12.2 s | 1.5, 2.3, 2.1 s |
| 100, 200, 300 x `:ets.insert`, ordered_set | 1.8, 5.0, 19.3 s | 2.0, 3.0, 8.2 s |

`:lists.keysort/2`, regular expressions and `Base` are as they were.

`scripts/compare_checks.sh` against `326aac4`, on its default list: 104
checks, 0 different. On twelve files with the checks that use ETS, in the
full tier: 218 checks, 23 different. Three of those (`eventually_*`) differ
between two runs of the same checkout, in which of several counterexamples
TLC finds. The other 20 have the steps of this change, one for each named
table that is created, each `:ets.info` and each use that fails, and the
verdicts are the same: `shets_bump` has 56 states for 54,
`node_steps_ring_apart` 1,509 for 1,213. `test/diagnosis_test.exs` counted
the uses of a named table without its creation and has one more now.
## Step 196: the order of what a death sends, and nodes

From a review of 0.1.0-beta.3. Every BEAM result below was seen on Elixir
1.20.5 with OTP 28.5.0.11, 100 to 300 runs on one node and 3 to 10 on two
real nodes. The programs are in `test/fixtures/order_fixes.ex`.

**Several messages of one death.** ERTS keeps the tables of a process and
the monitors of it in lists, in the order in which they came. The model
took the messages from a set, in the order of their terms: two named tables
`:order_zz` and `:order_aa` came to their heir in the wrong order, and so
did the messages of monitors with the tags `:zz` and `:aa`. Now a table that
a process made has its place by its id. One that it was given, by
`give_away/3` or as an heir, has a field for its place, which only such
tables have. `DOWN` messages of one process's monitors go by the
counter of its references.

**Several monitors with `async_signals`.** The `DOWN` messages had one
position on their way, so they arrived in any order. The BEAM has the order
of the monitors, and so has the model now. Between two nodes that is not so:
three monitors of a process of another node were answered 1, 3, 2 in 5 of 5
runs, and four in two different orders. There the model still has every
order.

**Tables and the life of their owner, with `async_signals`.** A dead process
was buried some steps after its death, and until then its tables were there
for processes that already knew it was dead (`Process.alive?/1`,
`Process.whereis/1`, a failed call). ERTS deletes or hands over the tables
first. Now no process takes a step between a death and the end of the
tables, if others can tell: with `shared_ets`, or if one of the tables
has a name (without `shared_ets` a new table of that name was a `badarg`).
The transfer message is a signal behind what the dead process has sent.
Left: on the BEAM somebody can see that the table is gone while the owner
still has its name. For that a process would have to be neither alive nor
dead for some steps; the result lists it as an assumption.

**`nodeup`.** `net_kernel` delivers it before any signal of the other node
that comes over the new connection. In the model such a message could be
first. Now nothing of a node arrives at another one while a process there
has the `nodeup` of that node on its way.

**`node_steps: :together` and a name that nobody has.** The `:noproc` of a
monitor takes its place behind what one process of that node has sent, and
with the steps together that process has always sent first. A run that has
such a `:noproc` is now checked again without the sends that go first, and
with the rest of the option.

**`Process.info(pid, :registered_name)`** was a step that waited for the
process and then a read together with the next effect. It is one call of the
kernel now, as `Process.whereis/1` is.

**Three nodes and a cut.** Both ends of a link that goes notice it at the
same step. On real nodes one end can be later. The model is as it was; the
result has an assumption for it when the code can cut a link or stop a node.

**An address on a node outside `nodes:`.** `GenServer.call/3` exits with
`{:nodedown, node}`, a monitor gets `:noconnection` and a message is lost.
The model had `:noproc`, `badarg` and `badarg`. On a node without a name
(no `nodes:`) a monitor of such an address is `badarg` on the BEAM too.

**The group leader** that a run starts with was one value for all nodes,
and `node/1` of it was `:nonode@nohost`. Each node has its own now. The
worker of an `:erpc` request has the leader of the caller, as on real nodes.

**Timers.** With `async_signals`, or with nodes, a timer waits until nothing
is on its way. That is not new, but the assumption said that a timer may
fire at any moment. It now says when it does not.

## Steps 194 to 197: validation

On `4a3c91d` (the four steps of the review of 26 December, the fixed
fingerprint function, GPT's `codex/process-laws`): `scripts/matrix.sh` gave
1,978, 1,980 and 1,980 passed, none failed, in 1,217, 1,346 and 1,260 s.
`scripts/check.sh`: 547 passed.

After it, GPT's `codex/registry-partitions`, `codex/followups-197` and
`codex/translate-next` merged together: `scripts/check.sh` 555 passed, their
own and the neighbouring test files in the full tier 111 passed, and the
default list of `scripts/compare_checks.sh` against `4a3c91d` 104 checks,
none different. The matrix has not run on these three.
## Step 198: `leads_to:`, `Laws.answered/1`, and `GlaCanRun` against `ENABLED`

The second part of `docs/design/FAIRNESS.md`.

**`GlaCanRun` was wrong for a step that has to wait.** Fairness is written with
a predicate of the kernel in place of TLC's `ENABLED` (step 192). If it says
that a process can go on where it cannot, a run that is stuck counts as unfair,
and a wrong program can pass. A step that asks about another process
(`Process.alive?/1`, a monitor, a link, `Process.exit/2`, a call) waits until
the signals that the process sent it before have arrived. `GlaCanRun` said
"can go on" there, on purpose: the signal was thought certain to arrive. With
the kernel of step 192 three of 167 programs compared differ
(`order_fixes_monitors`, `order_fixes_tags` and `late_lookup_restart_async`,
all with `async_signals`). The guard is an operator of its own now
(`GlaInLine`), and both the step and `GlaCanRun` use it. A message of a call's
reply that no call waits for is a message for `handle_info/2` in it too.

**The comparison.** `test/support/can_run.ex` checks in every state of a
scenario that `GlaCanRun`, `GlaCutNext` and `GlaCanPg` say what can happen. It
does so in two ways: with `ENABLED`, or, where TLC does not get to an end with
that (tasks, supervisors, `Registry`, `:global.trans/2`), with a step from each
state to a copy of it in which only the process in question can move.
`test/step198_can_run_test.exs` has 54 programs and a control, a kernel that is
wrong on purpose in either direction. It is `:full` and takes three minutes.

Once, by hand, the models of 571 checks of the suite were compared: 510 with
`ENABLED` (15 s for each), 46 of the others in the second way. None differs
with the kernel as it is. One did at first for the comparison's own fault: a
cut while a resolver of `:global` runs is not modelled and stops the check, and
the comparison wanted a cut. 15 did not finish in 20 or 60 s; no state that was
reached in them differs. They are programs with three nodes, or two and
`:global`: `global_races` (`told`, `both3`, `before_links_third`,
`before_watches_third`, `before_exits_third`) and `three_nodes` (`pg`,
`pg_line`, `global_heal`, `global_heal_end`, `global_pair_true_true`,
`_true_false`, `_false_true`, `_false_false`, `_wait`, `_wait_random`).
What `ENABLED` is not asked about: the other actions of the kernel, for which
fairness uses `ENABLED` itself.

**`leads_to: [{{Mod, :p}, {Mod, :q}}]`.** In every fair run a state with `p` is
followed by one with `q`, or is one. Bounds, cut-off, random search, replay and
diagnosis are as for `eventually:`. If `p` is true in no state the result is
`:not_covered`. TLC's trace does not say where `p` held, and TLC 1.7.4 has no
`ALIAS`, so TLC is run once more with the states of the trace as its initial
states; the text names the first state with `p` after the last one with `q`.

**`Laws.answered/1`** gives entries of `leads_to:`, one for each caller of each
server. The view has one more field for it, `gla_calls`, which is there only
for this law. What it does not see:

- Answers are not matched with requests. A caller that caught the exit of a
  call without an answer, and is answered in a later call, counts as answered.
- Requests of `send_request` are not calls here.
- A call that waits for ever in a program where nothing else goes on is a
  `Deadlock`, which is reported first.

`scripts/compare_checks.sh` against `de1b950`: 104 checks on its default list
and 22 of `test/step192_eventually_test.exs`, 0 different.

## Step 198 and three of GPT's branches: validation

On `97021f6` (`leads_to:`, `Laws.answered/1`, `GlaCanRun` compared with
`ENABLED`; `codex/registry-partitions`, `codex/followups-197`,
`codex/translate-next`): `scripts/matrix.sh` gave 2,024, 2,026 and 2,026
passed, none failed, in 1,718, 1,255 and 1,224 s. `scripts/check.sh`: 568
passed. The campaign on `supervisor` came after it and is outside the tests.

## GPT's suite time, profile, explain and export, three campaigns: validation

On `42201f8` (`codex/tlc-startup`, `codex/registry-lock`,
`codex/task-requests`, `codex/check-profile`, `codex/regression`):
`scripts/matrix.sh` gave 2,037 passed on OTP 27 and 2,039 on OTP 29, none
failed, and 2,038 passed with one failed on OTP 28, in 842, 853 and 866 s
(1,718, 1,224 and 1,255 s the run before). `scripts/check.sh`: 577 passed.
`scripts/compare_checks.sh` in the full tier against the tree before: 604
checks, 118 different, all of them in the tests of steps 124, 126 and 128,
whose scenarios changed (`observe:` for `one_outcome`), and in generated
programs.

The failure was step 96, "the winner of a name conflict reaches the third
node on rejoining": on real nodes the second process stayed in
`:global.sync/0` until the harness gave up, `{:not_finished, {{:ok, :ok},
:none, :none}}`. The check of the same test has that run as its `Deadlock`
(the last steps: bob in `gn_sync()`, carol waiting), and the test did not
allow real nodes to show it. It does now, and passes alone as before (three
times with the flags of a partition, three without). The matrix was not run
again for this.

## Step 199: where the processes of an unfinished run on real nodes wait

A run on real nodes that does not finish said only which processes had no
result. `where: true` of `TwoNodes.run/5` and `ThreeNodes.run/3` makes it
`{:not_finished, results, where}`: for each side without a result the stack
frames `{module, function, arity, line}` of its process, read from the node
before it is stopped (`limit_ms:` shortens the wait). Example:

    %{a: [{:gen, :do_call, 4, 262}, {:sys, :send_system_msg, 3, 759},
          {:proc_lib, :stop, 3, 1588}, {GenServer, :stop, 3, 1141}]}

The entry above on the matrix of `42201f8`, and the comment that came with
it, said more than was known. That the second process "stayed in
`:global.sync/0`" was not recorded by anything. And the `Deadlock` of the
check is not in `sync/0`: its `gn_sync()` step has returned, and bob waits in
the `receive` for the name conflict after it. The assertion matched the
returned call.

The model has three deadlocks in `global_challenger/2`, carol waiting for her
message in each: that receive, the `sync/0` before it (after the connection to
a) and the `sync/0` after the connection to c. The breadth-first search stops
at the first; with it taken out of the model's `Next` as a deadlock it stops
at the last, with both out at the other, and random searches find all three in
some seconds. "The winner of a name conflict reaches the third node on
rejoining" finds the three in every run, and an unfinished run of real nodes
has to wait, both processes, at the lines of one of them. A receive and the
`sync/0` before it have the same line in a trace and on the BEAM: the frames
of `:gen_server` above it tell them apart.

What exercises this on every run: "real nodes: the challenger waits where a
deadlock of the model has it" (the receive, which a late nodedown brings
about), the stop request that is never answered (after the full wait), and
`test/step199_where_test.exs` (short limits; one process is in `sync/0`).

Forty runs of the rejoining test on Elixir 1.20.5 and OTP 28.5, the last
twenty beside eight busy processes: four had an unfinished run of real nodes
(one of the first twenty, three of the others), all four in the receive, none
in `sync/0`. Two of the last twenty failed because a node did not start
within the 15 s of `:peer`. So real nodes have shown one of the three
deadlocks in this test, not the two in `sync/0`.

## Step 200: ordinary messages inside a node on their way

`async_signals: :all` (`true` and `false` are as before, anything else is
refused now). A message to another process of the same node is an entry of
`sys.doomed` of kind `"mail"`, as one to another node was already, and
arrives in a step of its own (`Reap`). So the place of a message among the
exit signals, links, monitors and `DOWN`s of the same sender to the same
receiver is the one these had among themselves, and between two senders there
is none. There is no second set of things in transit. The kernel has a
constant operator `GlaMailTravels`, false; the config of a check with `:all`
puts a true one in its place, so the generated modules do not change
with the mode off.

Covered: `send` to a pid, a name and an alias; casts; the request and the
reply of a call to a GenServer or a gen_statem, `GenServer.reply/2` with a
tag of the program's own; the `{:ok, pid}` of a start; system messages
(`:sys`, `GenServer.stop`) and their answers; the message of
`:ets.give_away/3`. A timer's message was on its way with `true` already.

At once, and why:

- a message of a process to itself: the BEAM guarantees it;
- the timeouts of a gen_statem and the answer to an asynchronous
  `cancel_timer`: the kernel's own, no second process sends them;
- what a `:pg` scope tells its monitors: the model of `:pg` has no process
  that would be the sender;
- the answer of a start that failed: it is in the mailbox at once, but counts
  only when what the process sent before it has arrived;
- the table that a process leaves to an heir if others cannot see the table.

What does not wait for messages in transit inside a node: a timer that
fires, and what `:pg` and `Registry` hear of a death. Time (`clock:`) and the
end of a run do wait.

Cost, distinct states and seconds of the whole check (1.20.5 / OTP 28, one
run each, other work on the machine, so the times are rough):

| program | `false` | `true` | `:all` |
|---|---|---|---|
| `gaps/relay.exs` | 41, 3.0 | 41, 1.9 | 121, 2.2 |
| a GenServer, two callers (`counter_fixed`) | 22, 2.7 | 22, 2.5 | 47, 1.7 |
| `Task.async`/`await` (`Fix.Task.async/0`) | 48, 4.4 | 90, 4.6 | 107, 5.3 |
| two tasks at once (`Fix.Task.two/0`) | 202, 5.1 | 616, 5.9 | 922, 5.1 |
| a supervisor with one worker (`Fix.Sup.elixir/0`) | 13, 5.5 | 13, 3.9 | 17, 5.3 |
| `Registry`, two callers for one key | 174, 5.5 | 174, 6.6 | 266, 6.8 |
| two nodes, a call cut (`Fix.MonitorOnItsWay`) | 4,540, 4.5 | 4,540, 4.9 | 6,502, 6.5 |
| Task stream `ordered3`, 1.21.0-rc.0, all ends | 2,077, 8.0 | 3,584, 9.8 | 48,937, 41.6 |

(The first two of the last row are from the campaign's README.)
On 1.20.5 all the ends of `ordered3` with `:all` were not found in 560 s;
its counterexample takes 76 s (35,182 states).

In 34 programs of the fixtures (GenServer, gen_statem, tasks, starts,
supervisors, `Registry`, `:pg`, heirs, timers, two nodes) every end with
`true` is among the ends with `:all`.

What it finds: `relay.exs` ends with `:relayed` too, and the Task stream
`ordered3`, which passes with `true`, has the `MatchError` on all three
versions, and on 1.21.0-rc.0 also `{:exit, :normal}` for a value. The BEAM
shows both (`campaigns/task_stream/README.md`). It shows the relay rarely:
`beam/relay.exs 60` on 1.20.5 had 0 in 6,145,838 this time, 4 in 2,107,641
in the campaign. So the tests ask of the BEAM only that what it shows is
among the model's ends.

A counterexample found with `:all` has no replay: a script cannot hold back
one message inside a node. `--replay` and `Replay.script/3` say so.

The assumption about delivery said that a message is in the mailbox when it
is sent and did not say what follows from that, nor that with `true` it can
stand behind an earlier signal of its sender. Now it says both, and with
`:all` which order is kept. Tests: `test/step200_local_messages_test.exs`,
and nine programs in `test/step198_can_run_test.exs`.

With the mode off, `scripts/compare_checks.sh` against the tree before: 104
checks, 0 different (default); in the full tier 604 checks, 36 different, all
generated programs (`grown_*`, `fuzz_race_*`): only the trace and its states
differ, by the names of temporary directories as far as the log prints them.

## Steps 199 and 200: validation

On `53ad1c5`, with two agents working beside it (the times are not
comparable with the run before): `scripts/matrix.sh` gave 2,059 passed on
OTP 27 and 2,061 on OTP 29, none failed, and 2,060 passed with one failed
on OTP 28, in 1,044, 1,099 and 1,082 s.

The failure was step 96, "real nodes: the challenger can replace the name
without a conflict". The test runs real nodes until a run is not the one in
which the conflict came in time, and expects that run to be the stuck one.
The run it met was `{{:ok, :ok}, {:ok, {:finished, true}}, {:ok, false}}`:
the conflict came, and the third node was not yet told. The test before it
allows that end and names it as one of load. It is now passed over here
too. The matrix was not run again for this.

## Step 201: `eventually:` and `leads_to:` with fewer states

Measured first (1.20.5 / OTP 28, one worker; seconds of TLC, one run each,
other work on the machine at times). "Safety" is the same program without the
entry, with the same `node_steps`:

| program | states, safety | with who moved last | with `last` | safety | `eventually:` before | after |
|---|---|---|---|---|---|---|
| a server on another node (step 198) | 75 | 146 | 156 | 1.0 | 1.5 | 1.5, small check |
| a server that answers late (step 198) | 210 | 509 | 514 | 1.1 | 2.7 | 2.8, small check |
| a supervisor restart | 38 | 49 | 49 | 1.3 | 1.5 | 1.5, small check |
| two pairs on two nodes (step 192) | 456 | 1,257 | 1,429 | 1.2 | 2.9 | 2.9, small check |
| a GenServer, three callers, a ticker | 470 | 1,242 | 1,297 | 1.3 | 2.7 | 2.8, small check |
| `:global.trans`, two nodes | 588 | 1,233 | 1,771 | 1.6 | 4.1 | 4.1, small check |
| the same GenServer, five callers | 12,670 | 39,722 | 42,867 | 6.2 | 67 | 17 |
| three nodes in a line, `:pg` | 41,216 | 151,413 | 170,261 | 17 | 315 | 51 |
| three nodes, `:pg` (step 96) | 146,464 | - | - | 59 | not in 900 | 226 |

Where the time goes. In the line of three nodes, with `last`, TLC's phases
"Checking temporal properties" took 8 s of all; the rest is the search. A
check without a property but with `last` in the states took 55 s (it has four
times the states), so most of the time is the fairness that TLC works out at
each step: for n processes 13 + 4n + n² conditions, each with what the kernel
says could be done. The tableau is small: one branch for `eventually:`, two
for two entries of `leads_to:`.

What was tried:

- **`last` reduced to what fairness reads: rejected.** Which process moved is
  nearly all that `last` multiplies (third column): at most 30 % fewer states.
- **Fewer conditions: rejected.** `<>[]` as `[]<>` in the first half of
  `GlaFair` and no `ENABLED` where nothing is on its way: 306 s and 315 s, 68 s
  and 67 s, which is noise. The kernel is as it was.
- **`-lncheck final`: rejected**, no more than 2 %, for the final phase is not
  where the time is.
- **The VIEW, with the steps noted: kept.**

Why the VIEW gave false passes. TLC keeps one step from a state to a state.
Where two processes lead from s to the same t, only the first one's is there,
with its `last`. The other one seems to starve, no run is fair, and everything
holds. The two turners of step 192 are that. But nothing else is lost, and the
steps that a state has do not depend on `last`. So `Next` now notes every step
of a state (the conditions it meets, where it leads) in a register before TLC
drops any, and the fairness asks the note: condition i is met by the step from
s to t if any step of i leads from s to t, if none leads away from s, or if one
of i leads from s to s. `priv/tla/GlaLive.inc` has the argument, also for the
runs that stay in one state. TLC asks of a state right after it has worked out
its steps only if the formula has no tableau, so the formula is of `[]<>` and
`<>[]` alone and a variable `gla_open` says for each entry whether what it asks
for is still to come. A note of another state stops the check with an error.

How it is used: the check begins as before, with `last`, and nothing changes
if that comes to an end below 2,000 states. From there on (invariant
`GlaSmall`) `live.cfg` goes on with the VIEW. If it finds a counterexample, a
third run finds it again with `last` and with the old formula, among the
states of that run only; the trace and the reason are taken from there. So a
counterexample is always one of the old formula too. The trace has every step,
but it can be another run than the small check would have shown: which of the
wrong runs TLC finds first differs. A scenario with `properties:`, `refines:`,
`props:` or `checks: [:no_unexpected_messages]`, which can read `last`, stays
with the old check.

What the evidence is:

- `GlaPlus.NotedSteps` (test support) compares over the whole model of a
  program each step's conditions with the kernel's actions, and each state's
  note with `GlaCanRun` and `ENABLED`. By hand on 63 programs of the fixtures
  (those of `test/step198_can_run_test.exs`, up to 14,291 states): no
  difference. Nine programs are in the tests, with two changes of the note that
  the comparison finds.
- The same 63 programs with three properties each, by both checks: 189 equal
  verdicts, passes, counterexamples and inconclusive ones. In three the reason
  names another way to go wrong (stuck, or ended).
- `test/step192_*` and `test/step198_leads_to_*` with every check forced to
  go on with the VIEW: 32 of 34 pass; the two others start `MC.cfg` again
  themselves and find `GlaSmall`.
- Controls: the VIEW without the note passes the two turners, and so does a
  note of one step for each pair of states; with the note the run is found.
  With one condition left out (a writer beside two that write for ever, a
  message to a process that always has another, the process that sends it) a
  right program has a counterexample with a cycle.
- The step 96 program holds for the node that only watches. For the one that
  waits for the cut it has a counterexample: a cut is not certain.

The test files of steps 192, 198 and 200 are not faster: their programs are
below 2,000 states, where the start of the JVM is most of the time. Seconds
before and after, `--include full`: `step192_eventually` 44.4 and 44.4,
`step198_leads_to` 46.7 and 47.0, `step198_can_run` 199.9 and 200.5,
`step200_local_messages` 43.1 and 43.2. Tests:
`test/step201_fewer_states_test.exs`.

`scripts/compare_checks.sh` against the tree before: 104 checks, 0 different.

## Step 201 and the gen_statem campaign: validation

On `8ba47d1`, with one agent working beside it: `scripts/matrix.sh` gave
2,074 passed on OTP 27, 2,076 on OTP 28 and 2,076 on OTP 29, none failed, in
932, 960 and 947 s. This run has the two changes to the tests of step 96
(the unfinished run with its places, and the late third node) as well.

## Step 202: what the gen_statem campaign found

`campaigns/gen_statem/` compared the kernel's model of `:gen_statem` with the
BEAM and found four differences and one thing unsupported that need not be.
Each was run again before the change, in the model and on the BEAM (OTP 28:
100 runs of each program, one outcome in all of them).

**When the timeouts of a callback start.** The callback changes the state and
asks for a timeout of 50 ms, the state enter call takes 100 ms, a cast comes
at 125 ms: the timeout first in the model, the cast first on the BEAM. In
`gen_statem` the timeouts of the callback and of the enter call are one list
(`TimeoutsR`, handed on by `loop_state_enter`), and `loop_timeouts` starts them
in the state transition, after the enter call. The kernel started those of the
callback with its return. Step 194 had put it right, but only for code with the
atom `update` (`GlaSmUpdates`): there the order can be seen without a clock,
since an update in the enter call is of what the callback asked for. That the
time at which a timer starts is another one too was overlooked. Now the
timeouts always wait for the enter call (`gla_acts` in the frame of the enter
call), and the constant is gone, also from the hand models under `test/`. What
the callback does to timers that run is as before: the event timeout and,
after a change of state, the state timeout are cancelled with its return. On
the BEAM that is after the enter call too, but one that fires during the call
is dropped then, so nobody sees the difference.

**Reasons after a bad action of a state enter call.** `gen_statem` ends with
`bad_state_enter_action_from_state_function` for `postpone` and for any
`next_event`, whatever its type, and with `bad_action_from_state_function` for
`{:postpone, true}`, which no clause of an enter call knows. The model had the
two reasons the wrong way round for `{:postpone, true}` and for a `next_event`
whose type is none. The code is the same in OTP 27, 28 and 29.

**A `'$gen_call'` message whose from is no `{pid, tag}`.** `gen_statem` makes
an event `{:call, from}` of it; the model had an `:info`. `gen_server` calls
`handle_call/3` with that `from`; the check stopped as unsupported. Both are
right now where the callback of the GenServer returns `:noreply`. A reply to
such a `from` still stops the check (`gen:reply/2` sends to a name, to an alias
in the tag or to nobody, or raises), and so does the end of the server in that
callback: if it is an error and is logged, `gen_server:client_stacktrace/1` has
no clause for the `from`, and the server ends with `function_clause` in place
of its reason; with the logger switched off it keeps the reason.

**`repeat_state` from a state enter call** was refused with "it has no end".
It is supported now: the call is made again with the same `OldState`, the
timeouts of all rounds are one list, `{:postpone, false}` of any round counts,
and `terminate/3` is given, after an exception in any round, the state and data
from before the first. Of the timeouts that wait only the last of each kind is
kept, so an enter call that repeats for ever has finitely many states; the
check then says that no run has an end.

**Timeouts with the same time in one list: left as it is.** The BEAM shows the
opposite order of the list, the model every order. `gen_statem` goes through
the list from its end and starts a timer for each with `erlang:start_timer/4`
and a relative time. That of two timers that expire at the same time the one
started first is delivered first is not in the documentation of `start_timer`.
So the order is not promised and the model stays wider.

Two confirmed behaviours of OTP were in the model already and are tests now:
the `update` of an event timeout is a timeout of 0 (any event has cancelled the
event timeout before), and `terminate/3` gets the old state and data after an
exception in the enter call but the new ones after a stop or a bad return.

One expectation of an existing test changed: `test/step84_review13_test.exs`
asked for `unsupported` for a GenServer that gets a `'$gen_call'` with the from
`:weird`. The BEAM calls `handle_call/3`, and the test now compares the two.

The campaign after it (`campaigns/gen_statem/README.md`): on OTP 28 450 of 455
programs agree and on OTP 29 449, and the model lacks no run of the BEAM
(before: 10 of 447 on OTP 28). What is left is the order of equal times, a call
with the timeout 0, and `call/3` with a timeout that is none. Of the 201 checks
with a broken kernel, among them the kernel's own old rules, none survives;
four of them had to be given another mutant, two of which had never caught
anything.

`scripts/compare_checks.sh` against the tree before: 104 checks, 0 different.
Tests: `test/step202_statem_test.exs`.
`test/step202_*` and `test/step194_*` with the full tier pass on 1.19.7/OTP 27,
1.20.5/OTP 28 and 1.21.0-rc.0/OTP 29 (42 on OTP 28 and 29, 41 on OTP 27, where one test of step 194 does not run); the 35 test files that mention
a gen_statem on 1.20.5/OTP 28: 392 passed.

## Step 202: validation

On `6c8c9f3`, with one agent working beside it: `scripts/matrix.sh` gave
2,090 passed on OTP 28 and on OTP 29, none failed, and 2,087 passed with one
failed on OTP 27, in 1,071, 1,049 and 1,237 s.

The failure was step 155, "a cut during the exchange of names is mended":
the run on real nodes did not finish, with no result of either process. The
helper of the second node looks for `:global`'s lock in a loop and tells
both processes when it sees it; here it did not see it, and both waited for
its message. Such a run has not come to the cut that the test is about. The
test now asks where the two processes wait (step 199) and makes the run
again, at most five times, when each is in its own receive; a process that
waits anywhere else, in `:global` for one, fails the test as before. The
shape of the frames was looked at on OTP 27 with a run made to wait. The
matrix was not run again for this.

## Step 203: `Laws.answered/1` request by request

A review said that a later answer can stand for an earlier call that never got
one. Step 198 had it in its list of what the law does not see.

**Where it was so.** The law was one predicate of a state that leads to
another: "a call of alice's is taken" to "the call she waits in is answered, or
timed out, or she has ended". Each caller has an entry of its own, so the
answer to another process never counted. Nor did a later answer help a server
that drops a call with `:noreply`: a timeout is not certain, so there is a fair
run in which the caller waits for ever, and that was found before
(`max_call_timeouts` or not). What passed, exhaustively:

| program (alice stays at the end) | before | now |
|---|---|---|
| the server answers call 1 after alice has given up (a timeout of 5), and call 2 in time | pass | counterexample |
| the same with call 1 alone, while bob has his answer | pass | counterexample |
| the server cuts the link when it has call 1 and does not answer, alice is told `nodedown`; call 2 is answered | pass | counterexample |
| the same with call 1 alone, while bob has his answer | not covered | counterexample |
| call 1 dropped (`:noreply`, a timeout of 5), call 2 answered | counterexample | counterexample |
| alice's call dropped (`:infinity`), bob's answered | counterexample | counterexample |

The first two passed because a timeout counted as "the caller is gone", the
third because of the later answer. In the fourth the call was taken in the step
in which the link went, and the state after it does not say so.

**What it is now.** A variable of the model, `gla_owed`, has for each pair of
server and caller the reference of the request that is owed
(`priv/tla/GlaOwed.inc`). References are not used again (`<<process, counter>>`)
and a process waits in one call at a time, so one reference is enough: that of
the call that is taken and has no reply yet, or that of the first one that was
over without a reply. The reply to that reference takes it away while the
caller waits, and the end of the caller; nothing else. The two predicates read
it, and the formula is still that of `leads_to:`. So both checks (with `last`,
and with the VIEW, whose key has `gla_owed` in it) ask the same.

The variable is in `MC.tla`, not in the liveness module of step 201 alone: the
small check is done with `MC.tla`, and the two predicates of a `leads_to:`
entry cannot say by themselves which call they mean. It is only in models of
scenarios with this law. `GlaKernel.tla` is unchanged.

**What is meant by it.**

- A call that timed out is not answered, whether the server had not taken it
  yet, answers it later, or has the reply on its way between two nodes. There
  was no option to accept timeouts and there is none now.
- A caller that has ended is owed nothing, also when it ended after it had
  caught the exit of a call. Tests of step 198 ask for that. So a client has to
  be kept (`keep_alive:`) for the law to say something of its last calls.
- A server that ends with the request breaks the law if the caller stays: no
  one else can answer that reference. A request that was in the mailbox when
  the server ended, or came to no server, was not taken, and the law says
  nothing of it.
- A reply that was on its way when a cut took it counts as an answer, as before.

The reason names the request, for example "the request without an answer is the
call that alice made to server in step 2, GenServer.call(#PID<server>,
:answer_after, 5): it timed out in step 4".

Cost (1.20.5 / OTP 28, one worker, seconds of TLC, other work on the machine).
The number of states is the same; a step costs more, since the model asks what
has become of the call:

| program | states | before | after |
|---|---|---|---|
| two callers with one call each, a server that answers late, a ticker | 514 | 3.4 | 4.2 |
| two callers with two calls each, all answered | 166 | 1.9 | 2.5 |
| the first with three callers (goes on with the VIEW) | 1,526 | 39 | 44 |

`scripts/compare_checks.sh` against the tree before: 104 checks, 0 different.
`test/step203_*`, `test/step192_*`, `test/step198_*` and `test/step201_*` with
the full tier: 92 passed on each of 1.19.7/OTP 27, 1.20.5/OTP 28 and
1.21.0-rc.0/OTP 29.

Tests: `test/step203_answered_test.exs`. The wrong programs and the right ones
run in both checks, and `GlaPlus.NotedSteps` compares the notes for one of
them. Two tests on the BEAM show that the calls without an answer have none
there (the programs with a cut were not run on nodes). No expectation of an
earlier test changed.

## Step 203: validation

On `90983cc`, with nothing of this work beside it: `scripts/matrix.sh` gave
2,120 passed on OTP 27, 2,122 on OTP 28 and 2,122 on OTP 29, none failed, in
1,420, 925 and 909 s. (Why the first pair took half as long again was not
looked into.) This run has the changed test of step 155 as well.

## GPT's tools, law, campaigns and suite time: validation

On `478c03c` (`codex/branch-coverage`: `mix gla.diff`, `mix gla.coverage`,
`Laws.exclusive_execution`, campaigns on `logger_olp`, Poolboy, Broadway and
PartitionSupervisor, batched checks, five changes to how the kernel is
evaluated), merged with steps 200 to 203. `scripts/check.sh`: 618 passed.
`scripts/compare_checks.sh` in the full tier against the tree before: 626
checks, 110 different, 16 only before, 1 only after. 71 have no trace of
`one_outcome` any more (the tests that only compare verdicts do not ask for
the second search; the ends are the same), 36 are generated programs, 3
with the 16 are checks that now run several small clients at once, and one
is new. The others are the same in verdict, states and trace.

`scripts/matrix.sh`, alone: 2,142 passed on OTP 27, 2,144 on OTP 28 and on
OTP 29, each with the same one failed, in 806, 809 and 807 s (1,420, 925 and
909 s the run before; the slow first pair did not come again). The failure
was step 201, "a trace has the steps that the small check shows": with the
kernel's steps in another order the small check finds the run in which the
timer's message arrives before `init/1` returns, the check by views the run
in which it arrives after. Both are runs of the program. The test compared
the steps of each process in order, and the arrival is shown under the
process though it is the clock's step. Arrivals are now compared as a set.
The file passes on the three pairs; the matrix was not run again.

## Step 205: what an operation leaves, and requests to an old owner

Two laws, each with a first real target. The kernel is not changed: both have
variables of their own, pasted into `MC.tla` for a scenario with the law only
(`priv/tla/GlaOperations.inc`, `priv/tla/GlaRoutes.inc`), as `Laws.answered/1`
has. `GlaPlus.Operation` marks the operation in the program.

**`Laws.resources_released/2`.** An operation is over when it returned, raised,
threw or exited, not when its process was killed. Left is what the process made
between the marks and still has: monitors, aliases, timers, links, processes it
started itself, ETS tables it owns, names, and messages with a reference of the
operation, of its timers, or the `EXIT` of what it linked to. The number of a
reference says in which operation it was made, so a monitor adds no states.
`allow:` lets kinds stay and `keep:` things.

**`Laws.no_stale_routing/2`.** The handoff is confirmed for a request when the
old owner was dead, or no longer returned by `owners`, when the operation began.
A request that began before is in flight and no violation. `confirmed:
:replaced` leaves out the gap without an owner. The owners are asked for in the
state a step starts from: TLC works out the parts of a primed expression again
for every use, and with the tables of a PartitionSupervisor that had no end.

Programs, on the BEAM (1.19.7 / OTP 27, 1.20.5 / OTP 28, 1.21.0-rc.0 / OTP 29,
the same counts on each):

| program | wrong | mended |
|---|---|---|
| a question by hand, late answer in the mailbox | 200 of 200 | 0 of 200 |
| a deadline whose timer has fired | 300 of 300 | 0 of 300 |
| a helper told to stop, not waited for | 300 of 300 | 0 of 300 |
| a kept pid after the handover, old owner alive or dead | 100 of 100 | 0 of 100 |

What the campaigns showed (their READMEs have the numbers):

- **Task, before Elixir 1.21**: `ignore/1`, `await/2`, `await_many/2` and
  `yield_many/2` with `on_timeout: :ignore` can leave the task's reply in the
  mailbox after they gave the task up. Confirmed on OTP 27 and 28, repaired in
  1.21.0-rc.0 (none on OTP 29).
- **PartitionSupervisor**: between the end of a child and its restart a lookup by
  key returns the dead pid. Confirmed on OTP 28 and 29. A call exits with
  `:noproc`, as for a name without a process.
- **Registry**: a lookup on duplicate keys returns a dead subscriber until the
  partition has cleaned up. Documented there.
- `GenServer.call/3` that times out, `receive_response/3`, Poolboy's checkout and
  transaction, a `:via` name of Registry, `resize!/2`: nothing.
- Gap: `{:via, module, _}` with a module other than Registry is nobody's name in
  the model, without a word (`campaigns/partitions/gaps/via_module.exs`). Not
  repaired here: it is the kernel's.
- Allowed on purpose: the process that `Task.shutdown/2` starts.

What the laws cannot say: a message without a reference of the operation; what
another process made for the operation (a server's monitor of the caller, a
supervisor's child); flags, `:global` locks, persistent terms, the dictionary; a
request that another process sends for the operation. An owner has to be in some
state's list to be an old one later.

Tests: `test/step205_laws_test.exs`. No expectation of an earlier test changed.

## Step 204: the fairness predicates against the steps of `Next`

Step 198 compared `GlaCanRun`, `GlaCutNext` and `GlaCanPg` with TLC's `ENABLED`,
and 15 of the 571 checks of the suite did not come to an end. (They are not
among the 54 programs of its test.) The check of a predicate does not need
`ENABLED`: the steps that `Next` has from a state say the same.

**The comparison** (`test/support/fair_steps.ex`). TLC takes the parts of a
next-state relation in their order. The first notes what the kernel says can
be done in this state, for every condition of `GlaFair`; the second is the
model's own `Next` and notes the conditions that each step meets, by the actions
themselves; the third stops the check if the two sets are not the same. The first
and the third have no successors, so the states are those of the model with
`last` in them. Each step is also compared with what
`GlaStepOf` (`GlaLive.inc`) says of it, and a process whose next step is a cut
by `GlaCutNext` must have a step that is one. The conditions for which
`GlaFair` uses `ENABLED` itself (those with no generated code) are compared
too, with that `ENABLED`. A kernel that is wrong on purpose, either way, and a
`GlaStepOf` that lacks an action are found.

**The 15.** They are nine programs: `global_heal_end` is `global_heal` with
another search, and the six `global_pair_*` are one.

| program | states with `last` | seconds | verdict |
|---|---|---|---|
| `global_races` `told` | 193,497 | 93 | same, every state |
| `before_exits_third` | 193,541 | 93 | same, every state |
| `before_links_third` | 615,145 | 352 | same, every state |
| `before_watches_third` | 996,938 | 652 | same, every state |
| `three_nodes` `pg_line` | 170,261 | 124 | same, every state |
| `three_nodes` `pg` | 598,749 | 666 | same, every state |
| `global_races` `both3` | 2,198,448 | 900 | same as far as it came |
| `three_nodes` `global_heal`, `_end` | 1,858,919 | 900 | same as far as it came |
| `global_pair_*` (six) | 1,963,273 | 900 | same as far as it came |

The last three have more states than an exhaustive check of the program
itself gets through (steps 96 and 155 search them at random). They were
also searched in TLC's simulation mode for 400 s each, where every step of each
state on the way is worked out (`both3` 3,279,148 states, `global_heal`
1,792,063, `global_pair` 2,358,259): no difference. And what they are made of was
compared in every state in smaller programs:

| what is in them | smaller program | states |
|---|---|---|
| a name on each side of a cut, the resolver's kill (`both3`) | the same code on two nodes (`first2`, `second2`; `waits2`, `answers2`) | 1,001; 2,425 |
| a name conflict that is told to its owner, a second registration (`global_heal`) | the same on two nodes (step 81, `global_name_conflict`) | 565 |
| cut, `sync/0`, new connection, `sync/0`, late messages of the name servers (`global_pair`) | `gives_up` on two nodes (step 187) | 1,891 |
| the reports of a cut on three nodes that share names (all) | `global_cut`; the same and `sync/0` | 645; 1,021 |
| ... and a new connection, with the exchange over it (all) | `Node.disconnect/1`, `Node.connect/1` on three nodes, one state of each view | 406,848 |
| registrations on three nodes that share names | three at once; one and two lookups | 916; 473 |

No small program was found that has a name and a cut on three nodes that share
names and comes to an end: a cut and one registration had 1,619,853 views
after 700 s, with 680,413 waiting (no difference). So the late messages about
names between three nodes (`gn_new`, `gn_told`, `gn_cut`) are compared only
in part of the states.

**All others.** The scenarios of the tests of steps 198, 200, 201 and 203, and
of 24 more test files (`:global`, `:pg`, `Registry`, clocks, links and
monitors between nodes, node restarts, `:erpc`, gen_statem, ETS): 502 programs, of
which 499 came to an end with 377,553 states in all, no difference. The three
others (`global_sessions_stuck`, `global_reconnect_three`,
`global_resolver_node_three`: three nodes with names again) had 300,000 to
500,000 states in 150 s, no difference. Every kind of condition is in at least one
of the programs, the rarest being `unlock` (one program) and `resolved`,
`late` (two). Twenty more on two and three nodes, from the
fixtures of steps 96 and 155 (157 to 35,819 states each): no difference.

Found: nothing to correct. The kernel and `GlaLive.inc` are unchanged.

**The values of `act`.** The kernel writes 41 of them. `GlaStepOf` knows all
but four, and these are rightly not certain: `init` (no step), `stall` (the
budget of timers or calls is used up; it stops the check), `node_down` and
`node_up` (faults; the kernel has no condition for them either). Four more are
certain only sometimes, and `GlaStepOf` asks the rest of the step: `down` and
`fartimeout` that use up the budget of timeouts, `signal` between two
nodes that are apart, and every step of a process that is a cut. A test reads
the kernel's text, so a new `act` has to be put into one of the two lists.

What the comparison does not say: a cut that `GlaCutNext` cannot know (in a
callback of a gen_statem, in `terminate/2`, behind a failed call) counts as
certain, as step 192 has it. The predicate and the step agree on that. And
whether these are the right conditions is a question to the BEAM, not to `Next`.

Tests: `test/step204_fair_steps_test.exs` (full tier, one minute; every kind of
condition). For all scenarios of some test files, by hand:
`scripts/fair_steps.sh test/step198_can_run_test.exs ...`. It runs the tests,
writes down their scenarios and compares each; `LIMIT=900` for more time,
`VIEW=1` for one state of each view, `RUNS=1000000` for a random search,
`ONLY=both3` for some names, `KEEP=1` for the scenarios of the run before.

## Step 206: names by `:via` of other modules, and a run that was seen once

**Names.** `{:via, module, name}` with a module other than `Registry` was
nobody's name in the model, without a word (found in step 205). On the BEAM
`module` is asked. Now the check stops and names the module
(`GlaViaOther`, `GlaViaText` in `GlaTerm.tla`).

| use | before | now |
|---|---|---|
| `GenServer.call`, `:gen_server.call`, `:gen_statem.call` | exit `:noproc` | stops |
| `GenServer.cast`, `:gen_server.cast`, `:gen_statem.cast` | `:ok`, lost | stops |
| `GenServer.whereis/1`, a step of its own or in a closure | `nil` | stops |
| `GenServer.stop`, `:gen_server.stop`, `:gen_statem.stop`, `:sys.terminate` (they ask `whereis/1`) | exit `:noproc` | stops |
| a start with the name: GenServer, `:gen_server`, `:gen_statem`, Agent, Supervisor, a supervisor's child | stopped, without the module's name | stops, with it |
| `:sys.get_state` (`sys.erl` and `gen.erl` from source) | calls `module:whereis_name/1` | the same |
| `:gen_server.send_request/2` | stops (any name that is no atom) | the same |
| `send/2`, `Process.monitor/1`, `Process.whereis/1` | badarg, as on the BEAM | the same |

A name of `Registry` whose key is neither `{registry, key}` nor `{registry, key,
value}` (a `FunctionClauseError` on the BEAM) was nobody's too and stops now.
`{:via, :global, name}` stops; `{:global, name}` is modelled.

**A link made again, on three nodes.** `:relinks`, `:passes`, `:ends_behind`
(step 128) once gave an outcome outside the model's three, on a busy machine with
tracing on. The assertion did not print it, so what it was is not known. It has not
come again (OTP 28.5.0.11; each run a new set of nodes):

| condition | runs | `{:none, :shutdown}` | `{:shutdown, :noproc}` |
|---|---|---|---|
| 12 schedulers | 110 | 110 | 0 |
| ... and 8 CPU hogs | 100 | 100 | 0 |
| `+S 2:2` | 100 | 100 | 0 |
| `+S 1:1` | 100 | 100 | 0 |
| `+S 1:1` and 8 CPU hogs | 60 | 60 | 0 |
| the large message of 0 to 10 MB instead of 64 MB, 12 schedulers | 150 | 96 | 54 |
| ... `+S 1:1` and 8 CPU hogs | 60 | 34 | 26 |

The third outcome of the model, `{:none, :noproc}`, was not seen. Nothing in the
model was changed for it, and the question is open. The test now prints what the
nodes gave, how often, and what the model has; a run that did not finish says
where each process waits, and a function that raised or exited is no outcome.

Tests: `test/step206_via_test.exs`, `test/step128_links_between_nodes_test.exs`.

## Steps 204 to 206 and the local_order campaign: validation

On `afaaf5c`, alone: `scripts/matrix.sh` gave 2,185 passed on OTP 27 and
2,187 on OTP 28, none failed, and 2,186 passed with one failed on OTP 29, in
1,288, 840 and 838 s. (The first pair was slow again, as two runs before and
not in the run between; not looked into.)

The failure was step 53, "via_duplicate: one outcome, the BEAM's". Its side
on the BEAM starts a registry named `Fix.R7.Dup` in a process that then
ends; the registry is linked to it and ends a moment later. The case before
it, `dup_update`, uses the same name, and its registry was still there:
`{:error, {:already_started, _}}` where the model, rightly, has the
`ArgumentError`. The BEAM side now waits (a second at most) until the name
is free. The file passes on OTP 29; the matrix was not run again.

## Merge of `codex/suite-next`: review and validation

Merged at `48373a1`, with the review's changes in `adcd915`: the tiers no
longer set `GLA_SHARE_TLC=1` (the matrix runs TLC as a check does without
the option); a program that stops a batch of choices in `test/support/fuzz.ex`
is compared alone again, so it is named and the others are still compared;
step 155, "the same on three nodes with a shared mesh", accepts a real run
in which the second registration is refused (seen once), and still wants
both to have the name in one of three runs.

Full-tier `compare_checks.sh` against `7dd1486`: 611 checks, 36 different
(generated programs, the path of the temporary directory in the trace), 11
only before (step 96 ran one seeded search in two tests, now once), 0 only
after; TLC 919 s before, 872 s now. `PARTS=4 scripts/check.sh`: 651 passed.

`scripts/matrix.sh` on `adcd915`, alone: 2,211 / 2,213 / 2,213 passed, none
failed, in 751, 778 and 771 s.

Open: `Laws.cleanup_on_return/2` and `resources_released/2` ask nearly the
same thing and only point to each other.

## Step 207: two operations of the code server, and two cleanup laws

**`:ets.whereis/1`.** The model has a named table under its name and keeps the
table's reference beside it (`:ets.info(t, :id)`); every operation already takes
either (`TabKey`). `whereis/1` gives that reference, or `:undefined`, and is
`badarg` for what is no atom (`EtsWhereis` in `GlaLib.inc`). The reference of a
table that was deleted is not that of the next one with its name. With
`shared_ets` the look at the name is a use, as `:ets.info/2` is; without it the
table of another process stops the check.

**`:erlang.module_loaded/1`.** The model has no load state, and none was added:
`true` for the modules of the scenario and of the libraries the model has (the
result lists that as an assumption), `badarg` for what is no atom, and for
another module the check stops and names it (`ModuleLoaded`). A stub can give
another answer, as `campaigns/code_server/queue.exs` does.

| function | model and BEAM |
|---|---|
| the start of `code_server:init/3`: rows by reference and by name | the same |
| `select/3` with its continuation, `first`, `next`, `give_away/3` by reference | the same; the new owner is told the name |
| no table, one without a name, a deleted one, its old reference | the same (`:undefined`, `badarg`) |
| the table of a server that ends meanwhile | the model has the row, `badarg` and `:undefined`; 200 runs gave nothing else |
| `module_loaded/1` of four modules; of what is no atom | the same |

The probes of `campaigns/code_server`: `:code.ensure_loaded/1` of the sample
still stops at `module_loaded/1`, now since the sample is no module of the
scenario. The startup gets past `whereis/1` and stops four lines later at
`:erlang.pre_loaded/0`. With that stubbed the next one is
`:init.fetch_loaded/0`, then `:filename.append/2`. None of them is modelled.

**`cleanup_on_return/2` stays a law of its own.** The question was whether it
is `resources_released/2` for the whole client function. Both were run, as
`invariants:` and as `finally:`, on the same programs with a mark around the
client's function (those of step 205 with their own marks):

| program | `cleanup_on_return` | `resources_released` |
|---|---|---|
| the task race of `test/cleanup_laws_test.exs`, broken and fixed, each resource | the same verdicts | |
| a monitor and a timer that another client has on it | pass | pass |
| `ask`, `deadline`, `helper`, `hire` of step 205 | the same verdicts | |
| `every` of step 205, mended | broken: two monitors made outside the operations | pass |
| a process that another client started | broken | pass |
| a process that a child of the client started | broken | pass |
| the client exits | broken | pass |
| the client is killed | broken | pass |
| a timer for a name nobody has | broken | pass |

So four things differ: whether the client has to come back, whose processes
count, whether a timer needs a living receiver (on the BEAM
`Process.read_timer/1` finds this one), and a monitor on its way to another
node, which counts for `resources_released/2` only (the same verdict in the
one program tried, found earlier). Folding them would need an option for
each. It would also not take the view's two fields away: `resources_in_use/2`
asks what a client has while it runs, and `gla_left` is empty until the
operation is over. The code is unchanged; the guide and the docs of the law say
what differs, and four of the programs are tests.

Tests: `test/step207_code_server_ops_test.exs`.

Not covered: `:ets.whereis/1` with `nodes:` has no test of its own, nor has
the replay of it. Whether a module of a library is loaded at that moment on the
BEAM is not compared: one that nobody has used yet is not.

Validation: the new tests, `test/cleanup_laws_test.exs` and
`test/step205_laws_test.exs` in the full tier, 36 passed on each of the three
pairs. `PARTS=4 scripts/check.sh`: 661 passed. `scripts/compare_checks.sh`
against `1062b94` (default list): 104 checks, 0 different. The matrix was not
run.

### After step 207: a timer for a name nobody has

One of the differences that step 207 found between the two cleanup laws was
a fault of `resources_released/2`: it took a timer for pending only if its
receiver was a living process (`LiveTimer`), so a `Process.send_after/3` to a
name that nobody has was not a leftover, while `read_timer` on the BEAM
finds it. It now uses the test of `read_timer` (`TimerHas`, not cancelled),
as `cleanup_on_return/2` does. The pinned difference in
`test/step207_code_server_ops_test.exs` became a test that both laws fail
for that program; no other expectation changed (35 passed: steps 205, 207
and the cleanup laws, full tier, OTP 28).

## Step 208: what the most expensive checks spend, and two things less

The aim was fewer states or seconds in the most expensive checks, with the
same verdicts and ends. Two changes were kept. The large three-node programs
of step 204 that do not come to an end gain nothing.

The benchmark: ten checks, one TLC worker, each with a limit of 900 s, and three
more to a fixed depth (below). Before is `1062b94`. `live_pg`, `live_line` and
`live_five` are two `:pg` programs of step 96 and a GenServer with five callers
and a ticker, with `eventually:`. Verdict, property and the set of ends are equal in
all ten (`-`: the check collects no ends). Seconds are those of TLC, all runs of
the check, once. The machine had other jobs (load 5 to 20), which came and went:
differences of up to 30 % between checks with equal states are that. CPU seconds of
repeated runs are below.

| program | result | states, generated, before | after | depth | ends | s before | after |
|---|---|---|---|---|---|---|---|
| `live_line` | pass | 41,342, 202,107 | the same | 31 | - | 89 | 37 |
| `live_five` | pass | 12,674, 45,405 | the same | 21 | - | 26 | 13 |
| `live_pg` | pass | 170,734, 848,673 | the same | 39 | - | 387 | 193 |
| `three_nodes_pg` | pass | 146,464, 749,063 | the same | 39 | 1 | 49 | 63 |
| `three_nodes_pg_line` | pass | 41,216, 201,927 | the same | 31 | 1 | 14 | 16 |
| `global_races_told` | pass | 52,968, 268,774 | 46,688, 237,008 | 37 | 1 | 10 | 11 |
| `global_races_before_links_third` | one_outcome | 159,780, 755,778 | 140,940, 667,044 | 45 | 2 | 30 | 33 |
| `global_races_before_watches_third` | one_outcome | 252,690, 1,425,680 | 222,546, 1,256,268 | 45 | 2 | 54 | 50 |
| `three_nodes_global_heal` | Deadlock | 100,311, 294,092 | the same | 33 | - | 19 | 15 |
| `three_nodes_global_pair_wait` | Deadlock | 381,801, 1,296,811 | the same | 29 | - | 66 | 49 |

Where the time goes (`mix gla.profile`): starting the JVM, parsing and
initialising take 1 to 2 s of each run of TLC, the search all the rest of these
ten. In the test files of steps 127, 128 and 140 it is the other way round:
89, 87 and 60 checks with about 1.5 s each, nearly all of it the start.
Nothing here makes those faster. In the search of `live_line` before, 61 % of
the samples were in the evaluation of the fairness formula, most of that
comparing states. In a safety check (`three_nodes_pg`, `before_links_third`)
52 to 60 % is the next-state relation, spread over it, and 15 to 32 % the
fingerprints of the VIEW.

### Kept: what a step meets is worked out once (`GlaLive.inc`)

TLC asks each of the 13 + 4n + n^2 conditions of fairness of each step, and
before that whether the step changed the state, each time by comparing all of
it. Now the first condition that is asked of a step works out the set of
conditions the step does not meet, and the others look it up in register 6.
They know the step by `gla_no`, a new variable that is not in the VIEW.

Why nothing else changes: the formula has the same conditions with the same
meaning. `[]<><<A>>_GlaHere` becomes `[]<><<A and GlaHere changed>>_gla_no`, and
`gla_no` is different after each step. The answer in register 6 is used only
if it has both numbers of the step: the register is emptied when TLC begins
with a state, and the steps of one state are numbered one by one from its own
number, so two of them never have the same. That the note is of the
state in question is still compared in full once for each state (`GlaKnown`).

`gla_no` cannot be a count over the whole run. That was the first version,
and the tests of step 201 and a comparison of 162 checks found nothing. But when an invariant fails, TLC works out the last step of the
trace again and looks for an equal state with all variables, does not find
it, and the check ended with "Failed to recover the initial state" in place of
a trace. The number now follows from the state and the order of its steps only.

The new fields have names that no state has. TLC orders the fields of records
by where it first reads a name. With `no` and `from` the fingerprints of all
states moved, and in nine counterexamples of step 203 TLC showed another of the
wrong runs (each tree the same one every time; other seeds of the fingerprint,
`-fp 1` to `-fp 5`, do that to the tree before as well, tried on one of them).

Controls (`test/step208_cheaper_checks_test.exs`): each condition of each step is
asked in the old way and in the new one, and they agree (by hand also on
`live_line`, 202,107 steps, `live_five` and step 203's `cut`). The answer of a
state's first step given for all its steps differs, and makes a right program
fail; numbers that go on over the run lose the trace. The files of steps 192, 198 (`leads_to`) and 203 with every
check forced to go on with the VIEW: 66 passed, before and after.

CPU seconds of `live.cfg` alone, each run twice:

| program | before | after |
|---|---|---|
| `:pg`, three nodes (170,734 states) | 420, 398 | 157, 148 |
| a GenServer, five callers, a ticker (12,674) | 25.9, 25.4 | 11.6, 12.2 |
| `pg_line` (41,342) | 93 (once) | 35.5, 34.2 |

(The two `:pg` programs with the first version of the number; with the kept one
`:pg` takes 158 and 155 and `pg_line` 34.2 and 34.3.)
The safety check of `pg_line` takes 18 to 20 s; of what is left 4 to 5 s are the predicate.

### Kept: an exchange of names that all have applied (`GnExSeen`)

When every node has applied an exchange, the two ends only delete their locks.
The exchange then has two lists of nodes, `ga` and `gb`. Whether an end is in
the first or in the second depended on the cuts before, and made states
differ. The VIEW now puts the ends that are in either into the first.

Why no end and no law can change: in the phase "unlock" `todo`, `dec`, `ops`,
`adda` and `addb` are empty, and the readers of the lists are these. (1) Who
waits for a lock reads `ga \cup gb`, which is the same. (2) `GnExLocks` asks
of a link between an end and a third node whether that node is in the end's list:
third nodes are left where they are; for the link between the ends it is true
without the lists. (3) `GnExCut` takes a third node out of one list: that
gives the same with the ends in either place. (4) `GnUnlock` ends the exchange
and drops both. The other operators that read them (`GnLateCut`, `GnUntold`,
`GnExDropSide`, `GnApplyAt`) do nothing in this phase. So two states that the
VIEW takes for one have the same steps, to states that it takes for one again.
Laws and views of a scenario do not get the exchange. The state keeps the
lists, since a replay reads them.

A counterexample of the large liveness check can come back to a state with the
ends in the other list; the second walk along it (`GlaAlong`) compares states
as the VIEW does. No program that needs this was found.

CPU seconds, three runs of each, before and after in turn:

| program | before | after |
|---|---|---|
| `told` | 14.5, 14.2, 12.0 | 13.1, 12.5, 11.1 |
| `before_watches_third` | 56.5, 54.3, 49.2 | 50.2, 46.9, 45.1 |
| `three_nodes_pg` (no such exchange) | 58.7, 61.1, 54.6 | 65.6, 59.9, 54.4 |

So 12 % fewer states and about 10 % less time where two nodes of three lose each
other, and nothing elsewhere.

Controls: the states of a program, as the VIEW has them, are the same with and
without the change, and fewer are kept; a VIEW without the lists loses
some of them.

### The comparison

`GLA_TIER=full scripts/compare_checks.sh` against `9cd6615`, the default list and
the files of steps 183 to 188, 192, 198, 203: 717 checks, 49 different, none in verdict,
property or ends, 0 only before, 0 only after. TLC 1,264 s before, 1,174 s now.

- 4 in the counts only, the reduction: `told` 52,968 to 46,688 states,
  `before_exits_third` 52,988 to 46,708, `before_links_third` 159,780 to 140,940,
  `before_watches_third` 252,690 to 222,546. The depths are equal.
- 36 generated programs in the path of the temporary directory only.
- 9 of step 203 (the check by views) in the trace, by the names of the fields.
  The names were changed after this run, and the files of steps 192, 198
  (`leads_to`), 201 and 203 compared once more: 133 checks, 2 different, in the trace
  only, and 3 only before and 3 only after, which have a random name. One is
  step 201's check with four workers, where the run that is shown changes from
  time to time. The other is step 203's `cut`: another wrong run of the same
  length. Not traced to its cause; the old and the new condition agree on
  each of its steps, and the numbers of its states are equal.

No test's number, expectation or tag changed.

### Tried and not kept

| idea | result |
|---|---|
| the number of the state before in place of a full comparison, on top of the kept change | is part of it: 33 to 35.5 s against 36.5 to 39 s |
| leave out conditions that cannot occur in the program (ticks, locks, names) | 32.5, 34.8 s against 33.8, 32.9 s: noise |
| ask only the signals that left `sys.doomed` | 33.0, 33.3 s against 33.8, 32.9 s: noise, and wrong if one of two equal messages moves up |
| `ga` and `gb` in the phase "apply" as well, when both ends have applied | `told` 45,468 against 46,688 (2.6 %); with `GlaGlobal` more operators read them; not worth the argument |
| the names of started processes by their node, not by the order of the start | `pg_line` 30,192 against 41,216: a symmetry, and pids, their order and the ends would change |
| forget the `:pg` view of a node whose client has finished | `pg_line` 36,640 against 41,216 (an estimate from the states' text); the scope goes on answering and sends its groups over a new connection, so what may go depends on the steps to come; no argument was found |
| the record `sys` as a tuple in the VIEW | `told` 11.7, 11.8 s against 11.4, 11.3 s; `three_nodes_pg` 55.6 against 54.8 s: slower |
| a field of the state that only keeps states apart (each left out in turn, on the states of `pg_line`, `told`, `before_links_third`, `global_heal`) | none: a field either merges nothing or is read by a later step |

### Validation

On `9cd6615`, Elixir 1.20.5 and OTP 28: the files of steps 192, 198, 201, 203, 204, 96, 155
and 208 with `--include full`, 163 passed; those of 192, 198 (`leads_to`) and 203 with every
check forced to go on with the VIEW, 66 passed; `PARTS=4 scripts/check.sh`: 663 passed.
The matrix was not run.

### The programs that do not come to an end

To a fixed depth, since the whole does not end:

| program | depth | states before | after |
|---|---|---|---|
| `both3` | 22 | 873,874 | 872,986 |
| `global_pair_*` | 28 | 379,171 | 379,171 |
| `global_heal` | 36 | 1,177,760 | 1,176,959 |

An exchange in the phase "unlock" with an end in the other list is rare in
them. What makes them large is cuts and reports in all orders (`gn`, `gnLost`,
`frame`, `gnEx`: no field can go).

## Step 209: a worker that had returned before its node stopped, and four operations

What the Horde campaign needed of the kernel (`campaigns/horde/gaps`).

**A returned worker was a crash.** A worker of `:erpc` ends with its answer as
the reason, `{Ref, return, Value}`. `NoCrash` takes that for no crash if the
process is in `sys.rpcw` (`RpcExit`), and a node stop took every process of the
node out of that set. So a call that had returned became a crash when the node
of its worker stopped later. Now the stop takes out only the workers that it
ends itself (`gla_ended`); these have the reason `$nodedown`, which is no crash
either (`Downed`). A worker that runs when its node stops is therefore as
before, and its caller has `{:erpc, :noconnection}`.

Each was run in the model and on two real nodes, with the same result:

| what ran on the node that stops | before | now |
|---|---|---|
| `:erpc.call/4` that returned, raised, threw, exited | `NoCrash` | pass |
| `:erpc.multicall/4`, `send_request/4` and `receive_response/1` | `NoCrash` | pass |
| `:rpc.call/4`, `multicall/4`, `async_call/4` (the same workers) | `NoCrash` | pass |
| `:erpc.call/5` on its own node, with a time limit | `NoCrash` | pass |
| a worker that returned, and the node started again | `NoCrash` | pass |
| a worker that still runs | pass | pass |
| a worker that was killed before the stop | `NoCrash` | `NoCrash` |
| `:erpc.cast/4`, a `Task.Supervisor.async_nolink/4` | pass | pass |

On the real nodes a monitor of the worker has `{Ref, :return, :yes}` as its
reason before the stop: the end that the model has.

The same pattern elsewhere. `NoCrash` and `SuccessTerminal` read the reason of a
process (`status`), which a stop leaves alone for one that had ended, the
scenario's `expect_exit:`, and `sys.rpcw`; no other set that a stop clears. So
casts, tasks and processes that were spawned are not affected: they end with a
reason of their own. `Node.spawn` in a scenario with a node stop stops the check,
as before. No law reads the reason of a process that the scenario does not name.
The replay had a fault of the same kind: its own `NoCrash` counted a returned
worker among the crashes of the nodes, so it said `REPRODUCED` for the false
alarm itself (`a crash of spawned1`). It leaves such a worker out now, as
`RpcExit` does.

A linked task is another matter. `Task.Supervisor.async/4` links the caller to a
task on the other node, and when the node stops after the answer and before the
news of the task's end has arrived, the caller ends with `:noconnection`. The
model has that run, and it was left as it is.

**Start options.** `gen:start` looks for `timeout`, `spawn_opt`, `debug` and
`hibernate_after` with `lists:keyfind/3` and passes over everything else, tuples
or not (`gen.erl` of 28 and 29 is the same file, that of 27 has the same
functions); none raises. `GenServer` takes `name` out with `Keyword.pop/2`
before, which raises if there is a name beside something that is no pair. The
model does the same (`GlaStartOpt` in `GlaTerm.tla`); `debug`,
`hibernate_after` and the case that raises stop the check and are named. Found
on the way: a `name:` among the options of `:gen_server.start_link/3` was given
to the process. On the BEAM it is nobody's (`GlaNoNames`).

**`{GenServer, :start_link, args}` as the start of a child.** `supervisor`
calls `apply(M, F, Args)`, and only exported functions of the scenario's modules
were candidates. The start functions of GenServer, `:gen_server` and
`:gen_statem` are now, under the same rule: the name has to be written next to
the module somewhere in the scenario's code.

**The application environment.** There was no option for it, only stubs. `app_env:
[app: [key: value]]` gives it. A key that is not listed has its default, and the
result names the call, the application and the key among its assumptions.
`fetch_env!/2` of such a key stops the check: on the BEAM it raises, but in a
scenario it is nearly always a value that was forgotten. A replay and `mix
gla.diff` refuse a scenario with `app_env:`, since they do not set it.

**`phash2`.** The hash of a term is the same on every node and release, so that
of a term which is written out at the call is computed when translating. That of a
term of the run stays unsupported: the model would have to compute the BEAM's
hash of atoms, tuples, maps and binaries (32-bit arithmetic with xor and shifts,
TLC's integers are 32 bits with a sign), "any bucket" would make false
counterexamples and a fixed one is wrong. All of merkle_map, libring and
`Horde.UniformDistribution` hash terms of the run, so the campaign keeps its
stubs for them.

**Bitstrings that are not whole bytes** stay unsupported. A binary is a sequence
of bytes in the model, and matching, building, comparing, `byte_size/1` and
the order of terms count in bytes. A length in bits would go through all of
them.

**The Horde campaign** without the stub of `Application.get_env/3` and the three
detours (`campaigns/horde/README.md`): the 13 scenarios that reach one of them,
on OTP 28, gave the same results.

Tests: `test/step209_returned_then_stop_test.exs`,
`test/step209_start_and_env_test.exs`.

Not covered: two nodes with different application environments, and `gen_statem`
with an option other than those tried. That `phash2` gives the same on the
releases checked is its documentation, and the test compares with the release
it runs on.

Validation: the new files and the 16 others that use `:erpc`, `:rpc` or
`Node.spawn` in the full tier on OTP 28, 381 passed; the new files on OTP 27 and
29, 39 passed on each. `PARTS=4 scripts/check.sh`: 669 passed.
`scripts/compare_checks.sh` against `a841b10` (default list): 104 checks, 0
different. The matrix was not run.

## Steps 207 to 209 and the Horde campaign: validation

`scripts/matrix.sh` on `6941db8`, alone: 2,266 passed on OTP 27, 2,267 and
one failed on OTP 28, 2,268 on OTP 29, in 861, 881 and 827 s.

The failure was step 96, "real nodes: the challenger can replace the name
without a conflict": the helper looked after its four seconds and the
incumbent's node had not yet the challenger under the name
(`{:stuck, true, false}`, and the third node still had the incumbent). The
test waits for the first run that is neither in time nor this one; what it
asserts of the stuck run is unchanged. The test passes on OTP 28; the
matrix was not run again.

Seen once under a load of 26, not in the matrix: step 155, "two nodes can
stay connected without exchanging names", gave `{:ok, [:c]}` on real nodes
(3 of 3 reruns pass). Not changed.

## Step 210: the options of a start, one by one

Reported: the kernel took every pair in a `spawn_opt:` for one that changes
nothing, so `spawn_opt: [bogus: 1]`, which no BEAM starts, was an exhaustive
pass; and of `[timeout: :infinity, timeout: 0]` it took the 0, and a server
whose `init/1` takes time was killed (`NoCrash`). Both were so.

**What the BEAM does.** Run on OTP 27.3.4.21, 28.5.0.11 and 29.2.1, with
`GenServer.start/3` and `start_link/3`, `:gen_server.start/3`, `start_link/3,4`,
`:gen_statem.start/3`, `start_link/3` and `Agent.start_link/2`: the same for all of them,
and on all three releases but for one row. `gen.erl` of 28 and 29 is the same
file. "raises" is an error `badarg` in the process that calls start
(`ArgumentError` for a `rescue`), no exit and no `{:error, _}`, and no process
is left. For a child of a DynamicSupervisor `start_child/2` gives
`{:error, {:badarg, stack}}`; a Supervisor does not start, with
`{:failed_to_start_child, id, {:EXIT, {:badarg, stack}}}`.

| in `spawn_opt:` | the BEAM | the model |
|---|---|---|
| `priority:` `:low`, `:normal`, `:high`, `:max` | starts | starts |
| `fullsweep_after:`, `min_heap_size:`, `min_bin_vheap_size:` an integer from 0 | starts | starts |
| `max_heap_size:` 0, or a map with `size: 0` (other keys are passed over) | starts | starts |
| `max_heap_size:` another size | starts, can be killed later; from 1 to 232 raises | stops |
| `message_queue_data: :on_heap` | starts | starts |
| `message_queue_data: :off_heap` | starts | starts with `async_signals: :all`, else stops |
| `async_dist:` a boolean | starts | starts |
| `:link` with a `start_link` | starts | starts |
| `:link` with a `start` | starts, linked to the caller | stops |
| `link: []`, `link: [:priority]` | **27: raises; 28 and 29: starts, linked** | stops |
| `scheduler:` an integer (in no documentation) | starts | stops |
| `:monitor`, `monitor:` anything | raises (`proc_lib`) | raises |
| `{:monitor}`, `{:monitor, a, b}` | raises a `case_clause` | stops |
| any of these with another value; any other key, atom, tuple or term | raises | raises |
| no list, or an improper one | raises | raises |
| an option twice | all are checked, the last counts | the same |

That there is no other option was tried too: every atom of the VM (4,098 to
6,204) alone and as the key of 13 values.

A name that is taken is found first: `{:error, {:already_started, pid}}`
whatever the `spawn_opt:`. The model has that order.

**Why "changes nothing" is right, or not.**

- `priority`: which process the scheduler takes. The model has every order of
  steps, so with any priority the BEAM's runs are among them. A property that
  something happens at last rests on the assumption that a process that can run
  does run, and a process of priority `:high` or `:max` that never waits can
  break that for the others.
- `fullsweep_after`, the two `min_` sizes: when memory is collected and how much
  there is. The model has neither, for any process.
- `max_heap_size`: the BEAM can kill the process at any allocation. 0 is no limit.
- `message_queue_data: :off_heap`: with many senders a message can overtake one
  of another sender that was sent before it (`campaigns/local_order`). Without
  `async_signals: :all` the model has a message in the mailbox when it is sent.
- `async_dist`: whether a process waits when the buffer to another node is full.
  A send in the model never waits, and one that waits is a later step.

**Several options with one key.** Of `timeout`, `spawn_opt`, `debug` and
`hibernate_after` the first tuple in the list counts (`lists:keyfind/3`), also
one that is no pair, which raises in `gen`; those after it are not looked at.
Of `name` the first counts too, and `GenServer` takes all of them out. The
kernel's `CHOOSE i \in names : TRUE` gave the first with TLC, but did not say so.
The places where the model reads a list of options:

| where | several | was |
|---|---|---|
| `GenServer`, `:gen_server`, `:gen_statem`: `timeout` | the first | **wrong** |
| ... `spawn_opt` | the first | **wrong**: each was read by itself, none refused |
| ... `name` | the first | right |
| ... `debug`, `hibernate_after` | stop the check | right |
| `Agent`, `DynamicSupervisor`, `Task.Supervisor`, `Supervisor` | the first: Elixir's own source (`Keyword`), then the row above | right |
| `Registry.start_link/1` (the model) | the first | stopped the check |
| `Task.async_stream` | the first (`Keyword.get`, as in Elixir) | right by reading |
| `:erlang.send_after/4`, `start_timer/4`: `abs` | the last | **wrong**: `true` if one is; and any other option passed, which raises on the BEAM |
| `cancel_timer/2`: `info`, `async` | the last | right |
| `:ets.new/2` | the last; `:set` and `:protected` undo nothing | right |
| `:ets.setopts/2` | raises | right |
| `:counters.new/2` | raises | right |
| `:atomics.new/2`: `signed` | the last; the model stops at any `false` | right |
| `unique_integer/1`, `Process.send/3`, `demonitor/2` | flags, twice is once | right by reading |
| `monitor/3`, `alias/1`, `monitor_nodes/2`, `spawn_opt/2,4`, `inspect/2`, `String.split/3`, `:binary.split/3` | only the lists that are written out in the code, else the check stops | right by reading |
| the idle timeout of a GenServer with `abs` (OTP 28) | the last | right by reading |
| a gen_statem timeout with options | the check stops | right by reading |

Found on the way: `name: :undefined` started a process with that name. The BEAM
gives `{:error, {:already_started, :undefined}}`; the check stops there now.
A `{:name}` or `{:name, a, b}` among the options of `:gen_server.start_link/3`
stopped the check, and is passed over now as on the BEAM.

Not covered: a size above what TLC's integers hold; `+hmqd`, `+hmax` and the
other flags of `erl` that change a default; `start_monitor`, which the model
does not have.

Tests: `test/step210_start_options_test.exs`. With the kernel of `b6e6eba` (every
row in a check of its own, and without the two rows for a child of a
Supervisor) 96 of 159 fail: 50 exhaustive passes with the wrong outcome, two
false counterexamples (both `[timeout: :infinity, timeout: 0]`) and 44 that
stopped the check, 41 of them where the BEAM's outcome is simple and three with
a less exact message.

Validation: the new file and that of step 209 in the full tier, 183 passed on OTP
27, and on OTP 29; on OTP 28 with the 26 other files that start with one of these
options or use a timer's or a `Registry`'s, 538 passed. `PARTS=4 scripts/check.sh`:
678 passed. `scripts/compare_checks.sh` against `b6e6eba` (default list): 104
checks, 0 different. No expectation of an older test changed. The matrix was not
run.

## Step 210 and the merge of `codex/tlc-throughput`: validation

Merged at `616fb44`. Before the merge, full-tier `compare_checks.sh` of the
branch against `b6e6eba`: 600 checks, 36 different (generated programs, the
path of the temporary directory in the trace), none only before or only
after; TLC 920 s before, 892 s now. `PARTS=4 scripts/check.sh`: 670 passed.

`scripts/matrix.sh` on `616fb44`, alone: 2,431 passed and 2 failed on
OTP 27, 2,435 passed on OTP 28 and on OTP 29, in 792, 793 and 799 s.

The two failures on OTP 27, neither in a file the batch changed:

- Step 46, "registry_down: one outcome, the BEAM's". The assertion did not
  say which half failed, the BEAM's outcome missing from the model's two or
  the model not having two. It says so now (`e79a961`). 6 of 6 runs of the
  file on OTP 27 pass. Not explained.
- Step 155, "both sides of a cut can have the name": the run of
  `Fix.GlobalRaces.Held` that is meant to give both the name for certain
  gave `{:yes, :no}`. Real nodes only; the model has both ends. Not
  changed, not explained; OTP 27 only so far.

The matrix was not run again.

## Step 213: names `{:via, module, name}` of the scenario's modules

Since step 206 such a name stopped the check unless the module was `Registry`.
Now the module's own functions are called, if they are code of the scenario.

**What the BEAM does.** Read in `gen.erl`, `gen_server.erl`, `gen_statem.erl`,
`proc_lib.erl`, `sys.erl` and Elixir's `GenServer`, then run on OTP 27.3.4.21
(Elixir 1.19.7), 28.5.0.11 (1.20.5) and 29.2.1 (1.21.0-rc.0) with a module that
does what it is told and writes down who called it: 423 rows, the same on all
three.

Lookups. All of them call `whereis_name/1`, once, in the calling process; none
asks whether the pid it gets is alive. What the caller gets:

| | a pid | `:undefined` | another value | an error | an exit | a throw |
|---|---|---|---|---|---|---|
| `GenServer.whereis` | the pid | `nil` | error `case_clause` | the error | the exit | the throw |
| `GenServer.call`, `stop` | goes on | exit `{:noproc, mfa}` | error `case_clause` | the error | the exit, bare | the throw |
| `:gen_server.call` | goes on | exit `{:noproc, mfa}` | exit `{{{:case_clause, v}, stack}, mfa}` | exit `{{reason, stack}, mfa}` | exit `{reason, mfa}` | `{:ok, v}` is the reply `v`, else error `case_clause` |
| `:gen_statem.call`, `:sys.*` | goes on | exit `{:noproc, mfa}` | error `case_clause` | the error | exit `{reason, mfa}` | the throw |
| `:gen_server.stop`, `:gen_statem.stop` | goes on | exit `:noproc` | error `case_clause` | the error | the exit, bare | the throw |
| `:gen_server.send_request` | goes on | the answer is `{:error, {:noproc, name}}` | error `case_clause` | the error | the answer is `{:error, {reason, name}}` | the throw |

`GenServer.call/3` refuses a bad timeout before it asks. With a pid of a node
that is not connected `GenServer.call` exits with `{:nodedown, node}`, as for any
pid, and `:gen_server.call` with `:noproc`.

Casts (`GenServer`, `:gen_server`, `:gen_statem`) call `send/2` in the caller, not
`whereis_name/1`, and are `:ok` whatever it does.

Starts (`GenServer`, `:gen_server`, `:gen_statem`, `Agent`, `Supervisor`,
`DynamicSupervisor`; with and without a link), in this order:

| where | what | then |
|---|---|---|
| the caller | `whereis_name(name)` | `:undefined`: a process is started. **Anything else**, also a dead pid or `:what`: `{:error, {:already_started, it}}`, no process. An exception is the caller's |
| the new process | `register_name(name, self())` | `:yes`: goes on. `:no`: `whereis_name(name)` again, `{:error, {:already_started, it}}` (it can be `:undefined`), the process ends `:normal`. Another value, or an exception: the process ends with it, `{:error, reason}`; nothing is unregistered |
| the new process, `gen_statem` only | `whereis_name(name)` | not `self()`: `{:error, {:process_not_registered_via, module}}`; `init/1` does not run, the name **stays** in the table |
| the new process | `init/1` | a server: `{:ok, pid}` |
| the new process, if `init/1` gives none (`:ignore`, `{:stop, _}`, `{:error, _}`, a bad value, an exception) | `unregister_name(name)`, before the starter is told | its value is ignored; an exception takes the place of the reason of `init/1` |

Nothing is called when a server ends later: a table that does not watch its
processes keeps the dead pid, and a new start gets `:already_started` with it.

A callback that is missing is an error `undef` on the BEAM, with the effect of an
error in the tables (a cast is `:ok`); the check stops.

**In the model.** The compiler puts `IF the name is such a tuple` before the
kernel's operation, and there calls a function of `GlaPlus.Prelude` that does the
above, in the calling process, with steps between as in any other code. The new
process runs `register_name/2` and `unregister_name/1` before and after its
`init/1` (segments `gla_via`, `gla_via_unname`, as those of `:global` in step 155).
Only where the scenario has such a module: the code generated for the program is
the same as before in all others (the table of atoms has one more, `$gla_via`). `{:via, Registry, _}` is the kernel's, as it was.

| operation | |
|---|---|
| `GenServer.whereis`, `call`, `stop`, `cast`; `:gen_server` and `:gen_statem` `call`, `cast`, `stop` | modelled |
| `:gen_server.send_request/2`, `:sys.*` | modelled |
| starts of the six above, also as children of a supervisor | modelled |
| `PartitionSupervisor` as the module | with `modules: [PartitionSupervisor]` |
| `:global` as the module; a module that is not the scenario's; one without the callback | the check stops and names module and function. For a start `whereis_name/1`, `register_name/2` and `unregister_name/1` all have to be there |

**Limits.**

- The stack trace in an exit reason is empty in the model, as elsewhere.
- A stub (`stubs:`) for one of the four functions is not used by these calls.
- The replay of a trace on real nodes was not tried with such names.
- Between nodes the names were tried by hand only: a module that asks the other
  node by `:erpc`, and the two answers for a node that is not connected, which real
  nodes give too on all three releases.

Races with a table in ETS, and with one in a server (whose callbacks are calls):
the model's outcomes are exactly those that the BEAM gives with waits that lead
to each.

- Two starts: one of them has the name, the other gets
  `{:already_started, pid}`. With a table that looks first and writes later both
  can start, and either has the name.
- A call and the end of the server: the answer, `:noproc`, or `:normal` for a call
  that arrives while the server ends.
- A start whose `init/1` gives `:ignore`, and another start: the second starts; or
  it gets `{:already_started, pid}` with a pid that is dead by then; or
  `{:already_started, :undefined}`, when the name was given up between the `:no`
  and the second `whereis_name/1`.

Tests: `test/step213_via_modules_test.exs`, every outcome next to the BEAM's. Two
of the eight checks of its fast tier fail when the name is not unregistered after
an `init/1` that gives no server. In `test/step206_via_test.exs` the 18 uses of a
name of `Fix.Via.Names` had `:unsupported` as the expectation, and have the BEAM's
answer now; nothing else there changed.

Validation (`main` at `0b85838` as the tree before; the load of the machine was
100 to 400 all the time). The new file and that of step 206 in the full tier:
285 passed on each of the three pairs. With the 12 other files that use a `:via`
name: 485 passed on OTP 28.

`PARTS=4 scripts/check.sh`: 681 passed, 6 failed, each a test in real time (step
77 `repeat_state`, four of `replay_launcher_test.exs`, step 205
`resources_released on the BEAM`). Run on `main` under the same load those six
fail too, and one more of `replay_launcher_test.exs`. The gate was not seen green.

`scripts/compare_checks.sh` stops at the first failed test, and on both trees
peer nodes did not start in time. So a copy of it was used that goes on:

- the default list: 104 checks, 0 different, none only before or after (17 tests
  failed before and 11 now, all with a time out in `:peer.start_it/2`);
- the 20 files with `:via`, `Registry` or `GenServer.whereis`, full tier: 211
  checks, 29 different, one only after. 18 are the uses of `Fix.Via.Names`,
  `:unsupported` before and a pass now. `via_global` and `via_partitions` are
  `:unsupported` as before, with the new text. The other nine, and the one only
  after, are `behaviour_fixes_machine`: a test of step 194 failed before its check
  in the tree before (a timer on the BEAM), and the checks after it have a number
  one lower; each of the ten equals its counterpart. Failed tests: 5 before and 4
  now, peers that did not start and real timers.

The matrix was not run.
## Step 212: a worker that nobody owns

`Laws.no_orphan_workers/3`, from the findings about Horde: a child that runs and is in
no supervisor's record, so that nobody lists, stops or restarts it; and the
other way round, a record whose process is dead. `Laws.covers_workers/2` is its cover.

Decided:

- **Owner**: an instance, as the other laws of `GlaPlus.Laws.Distributed` name them, or a
  name that is registered during the run, since supervisors mostly are. A misspelt
  name owns nothing, so the law fails as soon as a worker runs.
- **Record**: `{Mod, :fun}` of the view and the instance, that returns pids, or
  `:supervisor`: the state of OTP's `supervisor` or of `DynamicSupervisor`, and of the
  supervisors among their children.
- **Worker**: every process started during the run but the owners. The model does not say
  who started a process, and a law that asked would need a variable. The other way of being
  wrong is loud: a helper that `keep:` forgets is reported.
- **Grace**: as an invariant the law asks only when every living owner is at rest (between
  two callbacks, an empty mailbox, no message, exit or `DOWN` on its way, no linked or
  monitored process whose end is still to be told). `grace: :none` asks always.
  `resources_released/2` has the end of a marked operation for this; an owner has no mark.
- **Eventually**: not built. For owners that copy their records `finally:` says what the runs
  come to that end. For a run that does not end, `eventually:` with this law is no use: it is true
  at the start. `leads_to:` would need an entry for each worker ("this one is an
  orphan" leads to "it is known or has ended"), since "some worker is an orphan" can stay
  true while each of them is found in time. The workers have no names before the run, so
  it needs entries by the place in `view.started` up to `max_spawns`, and a timer of the copy that
  is fair and has no budget: a run that a timer's budget cuts off is no counterexample.

No variable, hence no states: the same 179 with and without the law. What the view has
for it (`registered`, `states`, `tables`, who is busy) is in `priv/tla/GlaOwners.inc`, pasted
for a scenario with the law only. The kernel is unchanged. The reason names the process
and the step in which it was started or ended; the model works that out only where the law is
false. Without the condition about news on its way, a correct server fails (the state
between the end of a child and its `EXIT`).

A property function that raises inside a call within another one was reported as "calls
deeper than the bound max_stack". It is reported with what it raised now; the verdict is
`:unsupported` as before.

| program | invariant | at the end | BEAM |
|---|---|---|---|
| a server with a correct record | pass | pass | nothing |
| the record goes before a start that says `:ignore` | orphan | orphan | alive, not listed |
| the record of a child that ended stays | dead child | dead child | listed, dead |
| the correct one, `grace: :none` | orphan (the window) | | |
| `DynamicSupervisor`; under a `Supervisor`; `simple_one_for_one`; one on each of two nodes | pass | pass | |
| `DynamicSupervisor` with `delete_child/2` replaced | dead child | | not run |

Replay on real nodes does not ask the law: the states and tables of processes started during
the run are not read there. It says so.

Tests: `test/step212_orphans_test.exs`.

Validation: format and compile without warnings. The new file with those of step 205 and of
the cleanup laws, full tier, OTP 28: 37 of 38 passed; one real-node test of step 205 took
longer than its 60 s with other work on the machine (load above 100), and passed alone in
22 s. The new file on 1.19.7/27.3.4.21 and on 1.21.0-rc.0/29.2.1: 16 passed on each.
`PARTS=4 scripts/check.sh`: 688 passed. `scripts/compare_checks.sh` against `0b85838`
(default list): 104 checks, 0 different. No expectation of an older test changed. The matrix
was not run.
## Step 211: tests with real nodes do not depend on how fast the machine is

Several tests that run real nodes failed now and then under load, each time a
different one: steps 46, 53, 96, 128 and 155. This step went through every test
that runs a fixture on the BEAM and compares, and removed the reasons they have
in common. Only files under `test/` changed. No accepted outcome was added that
the model does not have, and the model did not change.

### Inventory

Lines are those of `0b85838`. The classes: **(a)** the real outcome is one of the
model's; **(b)** the real outcome is this one, for certain, where the program has
others; **(c)** the outcome depends on a time that runs on the real machine;
**(d)** it depends on what the test before left. An assertion that the real runs
equal the one outcome that an exhaustive check has is (a). A line counts once,
in the class of what could make it fail.

| file: lines | class | what could go wrong |
|---|---|---|
| step 83: 101 (three tests) | c | the helper looks after 4 s, busy or not; an incumbent's node that is late was no `stuck` |
| step 83: 77, the three name conflicts | b | the model's deadlock on real nodes was a failure |
| step 96: 191 | c | the links are read after 1 s; the third node may not have been told |
| step 96: 362 | c | a run that needs more than 20 s is taken for a deadlock |
| step 96: 403 | c | as step 83: 101; one early outcome was passed over by its value |
| step 96: 439 | c | looks after 2.5 s, before the helper's 4 s |
| step 96: 517 | b | only the usual ends, though the file shows that the model has two more and a wait |
| step 99: 143, 176, 223 | c | "no answer" is 300 ms, "nobody asked" 600 ms |
| step 117: 110 (`asks_late`, `nobody`) | c | an answer that comes 100 ms after a time limit of 10 ms; 1 s for `:noproc` |
| step 120: 95 | b | `:noproc` in every run; the model has `:noconnection` as well |
| step 126: 226 | c | 200 ms for a DOWN that has been sent |
| step 138: 43 (`shared_timeout`) | c | 40 ms between the end of the stop's time and that of the server; a late caller gets `:timeout_value` (steps 138, 149) |
| step 138: 43 (`stop_dying`, both), `give_up_and_cut`, 154 | c | the stop request has to arrive within 400 ms; the link is looked at after 300 ms |
| step 140: 50 (`erpc_one_late`, `deadline`, `local_worker`, `leftover`), 242, 253, 355, 431 | c | 100 ms for a node that is to answer in time, 300 ms for a process that is to be gone |
| step 140: 387 | b | one of three runs had to be the interesting one |
| step 148: 328 | c | 50 ms for every start, only one of which is to run out of time |
| step 155: 126 | b | both names, for certain (see "Held" below) |
| step 155: 151 | c | the result of the first process within 5 s |
| step 155: 184 | b | one of three runs; and an outcome allowed by hand that the model does not show |
| step 155: 270 | c | the lock can be missed: the run hangs |
| step 155: 346, 364 | c | the lock can be missed, told apart by where the processes wait; links read after 2 s |
| step 155: 379 | c | a look for one second; the runs that missed were told apart by their outcome |
| step 155: 399 | c | runs that did not finish were left out; `sync/0` "waits" after 1.5 s; two ends allowed by hand |
| step 155: 422 | c | `:neither` after 10 s |
| step 197: 115 (three rows) | c | 2 s for a message that is to come |
| step 199: 42, 59, 68, 73, 84, 94, 101 | c | every process is at its place after 300 ms |
| auto_connect: 14, 19 | c | the link is looked at after 500 ms; the message waited for 2 s |
| step 194: 56, step 202: 57 | c | the order of timers that are 10 to 100 ms apart, on this VM |
| step 22: 81 to 116 | c, d | 2 s for an answer; the named table of the run before |
| step 53: 68, step 55: 84, step 58: 65, step 210: 184 (one case or two each) | c | a timer of 10 or 20 ms against a few steps of the program; 50 ms for a message |
| steps 37: 120, 137; 38: 57, 69; 39: 59; 41: 86, 94, 111, 119; 44: 53, 68; 46: 49; 53: 68, 81; 196: 73, 133; 206: 69 to 106; 209: 66 to 102 | d | the names of the case before: its processes are linked to one that has ended, and end a moment later |
| `replay_launcher`: 13, 24, 38, 58, 72, 118 | c | 2 to 5 s in which a script has to start one or two VMs and get somewhere |
| step 77: 32 (`repeat_state`) | c | a look 60 ms into a timeout of 100 ms |
| every test without a `timeout:` (step 205, step 199) | c | ExUnit's 60 s |
| `assert_receive` without a time in steps 26, 27, 197 (and 33, 35, 43, 47, 56) | c | 100 ms, ExUnit's default |
| every run on two or three nodes, 31 files | c | a node that needs more than 15 s to boot (`:peer`'s limit) |
| steps 88, 91, 94 (translation), 103, 119, 122, 124, 128, 129, 131 (kernel review), 166, 167, 194 (remote stop), 209 (returned), `erpc_abandon`, `erpc_deadlines`; the rest of 83, 96, 99, 117, 120, 126, 138, 140, 148, 155, 196, 197 | a | nothing found |
| steps 1, 6, 13, 15 to 17, 25, 32, 36, 40, 42, 45, 48, 50 to 52, 57, 61, 191, 193, 195, 200, 207 | a | nothing found |
| replays: steps 41, 49, 54, 106, 130, 131, 139, 141, 147, 148, 156, 169, 171, 174, 176, 182 to 184, 192, 197, 198, 200, 209, `examples_distributed`, `replay_*` | not classed | the scripts have limits of their own (`priv/replay`), which this step may not change |
| `:upstream` files: steps 7, 10, 11, 23, 33 to 35, 43, 47, 56, 82, 86, 87, 90, 92, 94, 97, 98, 101, 102, 104, 109, 125, 153, 159, 163 | not changed | not part of the tiers |

In the files that are not `:upstream`, 261 lines in 68 files compare with a real
run (lines of helpers included, replays not): about 185 are (a), 6 (b), about 46
(c), 24 (d). Beside them, (c) for `assert_receive`, the time of a test and the
boot of a node, which are not lines of their own.
(The count is by reading. Among the (c) are lines that never failed.)

### What was done

`test/support/real_runs.ex` (`GlaPlus.RealRuns`) has what the tests share:

- `among/2`: every run is one of the model's outcomes; else all the runs are
  printed with their counts.
- `shows/4`: each run has to be allowed, and the wanted one is seen in at most 20.
- `counted/3`: makes a run again if a process returned `{:missed, why}`. The
  fixture says that it did not get to the moment the test is about. The outcome
  is never what decides it.
- `alone/1`: a case on this BEAM is over when the names of processes and tables
  that it registered are free.
- `on_time/3`: for programs whose timers have one order (steps 194 and 202). The
  processes of the run are traced. A run is made again, twice at most, only if it
  gave the same things in another order and one of its own moments (a timer, the end
  of a sleep, a message, what a process does after its last one) came late by the
  margin or more. Anything else fails at once. The model is not part of it.
- `two/5`, `three/4`: `TwoNodes.run/5` and `ThreeNodes.run/4`, made again (nine
  times at most) when the harness could not start, connect or ask the nodes: one
  does not boot in 15 s or ends, a call of the harness has no answer in 5 s, its
  own `Node.connect/1` gives false. Once the functions of the program run this is
  excused once only, since a program can block its node. What a program does is a
  result and is returned; a run that does not finish is not made again.

Every run that is made again is printed. `test/real_runs_test.exs` tests these rules.

The nine `assert_receive` without a time have 10 s, written there, and the four files
of steps 194 (remote stop), 199, 205 and auto_connect a `timeout:` of their own. A
script of `replay_launcher` that is to be stopped at a deadline is run again with a
later one if it had not printed its lines by then.

Fixed waits became conditions, in the fixtures, on real nodes only where the model
runs the same function (its program did not change): a name server that has
forgotten a node, a mailbox that is not empty, a link that is there, links that
have not changed for a second, a challenger that waits for a conflict while both
nodes have it under the name. Where a fixture asks `model?()` (`await_link/1` of
step 140) the model and the real nodes run different waits: the model has 300 ms of
its clock, a real node looks for the link and then waits for 300 ms. The comparison is then
of the two programs' results, not of one program. Where a real time is the subject it is longer than
before, or the harness has the limit.

### Expectations that changed

| test | before | after | why |
|---|---|---|---|
| step 155, "both sides of a cut can have the name" | `Held` gives `{:yes, :yes}` in 3 of 3 | each run is one of the model's ends, and `{:yes, :yes}` is seen; the first registers when its name server has forgotten the other node | the nodedown can be late |
| step 155, "the exchange then ends the process ..." | 3 of 3 runs end with the kill | each run is one of the model's ends, the kill is seen in one of 9; one limit of 60 s, and a run that does not finish fails | the model has `{:yes, :no}` too |
| step 155, "the same on three nodes ..." | three ends by hand, both in one of 3 | both in one of 20; any other end is searched for in the model; a run in which the second node waits for its message for ever is accepted if a search finds that deadlock | the third end by hand, `{:no, :yes}`, was not found by ten searches |
| step 155, "... is on one node before the other" | the first run of 10 that is not `both` | each run one of the model's; runs that missed the lock say so | |
| step 155, "a cut during the exchange of names is mended" | `{[], [:right]}` in 3 of 3 | the links left are one of the model's two ends, `[:right]` is seen | the model has `[]`. `Node.list()` right after the disconnect is no longer compared |
| step 155, "a replacement that comes too late ..." | `{true, [:none, :left]}`, others by pattern | `[:none, :left]` seen; `[:left]` allowed as long as the model has the end with the first node's name; a request before the cut is a miss (traced), a name that is lost at the cut without one fails | |
| step 155, "two nodes can stay connected ..." | `{:sync_waits, [:b]}` or `{:ok, []}`, unfinished runs dropped | the wait is seen; any other end is searched for in the model; an unfinished run fails | `{:ok, [:c]}` is an end of the model |
| step 96, "three nodes show the usual ends of a rejoin" | the two usual ends | the four ends and the wait in `sync/0` that the file finds in the model; a usual one is seen; a wait has to be at the line of the model's | |
| step 96, "the challenger can replace the name ..." | `{:stuck, true, true}` after 4 s, one run passed over | `:stuck` when it has waited for a second with both nodes having it under the name | the helper looked too early |
| step 96, "the challenger waits where a deadlock ..." | looks after 2.5 s | no helper; 30 s, and every run before the one that waits has to be one of the model's | |
| step 96, "the winner of a name conflict ..." | 20 s, `{true, false}` allowed by a search | 60 s, any end is searched for | |
| step 96, the links after a cut | read after 1 s | read when both ends of each link agree, one is left at most, and nothing has changed for a second, all in one run; else the test fails and prints what each node saw | |
| step 83, the three `late_...` | as step 96 | as step 96 | |
| step 83, the three name conflicts | every run finishes | the deadlock that the model has is allowed, at the lines of its trace; the count is printed | |
| step 120, "a round trip after the monitor ..." | `:noproc` in every run | one of the model's, `:noproc` seen | the model has `:noconnection` |
| step 140, `cut_by_server` | one of 3 runs | one of 20 | |
| step 46, `registry_down` | the BEAM's term equals one of the model's | the same with pids numbered on both sides | the entry of the ended process could never be equal |
| step 138, one timeout for both waits | 80, 80 and 120 ms | 800, 800 and 1,200 ms, the same expectation | `{:error, :timeout_value}` once under load: `proc_lib:stop/3` with a negative rest of the time, which `clock: :quiet` leaves out |
| step 197, three rows of `send/3` that end with `:ping` (`cut_connects`, `cut_value_connects`, `linked`) | the receiver is `hears/1`, `:silence` after 1 s | it is `gets/1`, without a time, in the model and on real nodes: another program. The check has to pass and be exhaustive, since a lost message is a deadlock now | a slow node said `:silence` |
| step 194, one row of the idle timeout | 140 ms, 10 ms before the mark | 110 ms, 40 ms before it, the same expectation | the margin |
| step 77, `repeat_state` | 60 ms into a timeout of 100 ms | 600 ms into 1,000 ms, the same expectation, no retry | the margin |
| steps 117, 140, 148 | `:noproc` with `1000`; `max_int:` | `5000`; larger | the times in the fixtures |

Unchanged expectations with other times in the fixture: steps 53 (`timer_to_name`),
55 (`timer_order`), 58 (`kill_task`), 99, 126, 138, 140, 148, 197, 210 and
auto_connect. The programs do the same with longer times or with a condition.

### The four that were not explained

All with nodes of their own for each run.

1. **Step 155, `{:ok, [:c]}`** ("two nodes can stay connected without exchanging
   names"). The program alone, 8 CPU hogs, load about 100: 1 of 150 on OTP 28 with
   `+S 2:2` (also `{:ok, []}` 5, `{:ok, [:b]}` 1, the wait 143), 0 of 100 on OTP
   27 with `+S 1:1` (`{:ok, []}` 21). A legal run that the model has: a random
   search for the same program without the slow name servers finds it with the
   first seed. The first node ends connected to the third only, because the name
   servers cut the link to the second again to prevent overlapping partitions.
   The list of allowed ends was too short.
2. **Step 155, `Held` gave `{:yes, :no}`** on OTP 27. As it was, 0 of 700 under 8
   hogs (300 with 12 schedulers, 200 with `+S 1:1`, 200 with `+S 2:2`). With 300,000
   monitors that make the first node's nodedown late: 17 of 20 on OTP 27, 13 of 20
   on OTP 28, 15 of 20 on OTP 29. In each of them the first name server still had
   the second node among the known ones and the second node had the name before it
   registered; without the monitors 20 of 20 gave `{:yes, :yes}` on each. A legal
   run that the model has (the test asserts both ends). `Held` held back the
   exchange of names, not the nodedown. It waits for that now.
3. **Step 128, an outcome outside the three** ("a link made again ..."). Not
   reproduced: 0 of 400 (100 each on OTP 27 with `+S 2:2` and `+S 1:1`, on OTP 28 and
   29 with `+S 2:2`, load 100 to 270), after 0 of 780 in step 206. All 400 gave
   `{:none, :shutdown}`. **No verdict.** The test prints the outcome if it comes again.
4. **Step 46, `registry_down` on OTP 27.** The file on unchanged `0b85838`, OTP 27,
   load 90 to 175: 3 of 20 runs failed, each with `{:already_started, pid}`. The
   program alone 0 of 5,000 on OTP 27, 28 and 29; straight after the case `registry`
   1 of 5,000 on 27 and 29. An artefact of the test: the `Registry` of the case
   before is linked to a process that has ended and has not ended itself yet. The
   same in step 53, where one name was waited for, and in eight other files.

### A run that the model lacks

`news_a_sends` of step 96, once on OTP 28: the first
node cuts the link to the third and sends it a message, which connects them again.
In one run none of the three processes finished, each waiting in the receive after
that (`breaker_sends/2` for the nodeup, `watcher_hears/2`, `bystander/2`). In the
same minutes the machine had no local ports left for some seconds at a time: nodes
ended at the start with `register/listen error: eaddrnotavail` and the harness's
`Node.connect/1` gave false. A connection that `send/2` asks for can fail, and the
message is lost then. In the model it succeeds unless `auto_connect` is off; no
assumption says so. That the connection failed in this very run is concluded, not
seen. The outcome is **not** allowed by the test, which fails if it comes again.

All other outcomes that were seen are in the model.

### Runs under load

A run is one file with `--include full`. The load is the machine's (12 cores): it
had other work all the time, and memory was short (14 GB of swap in use).

| what | load | runs | failed for an outcome | failed because the harness could not start or connect nodes |
|---|---|---|---|---|
| `0b85838`, 27 of the files once or twice, OTP 27, 28, 29 | 135 to 455, 8 hogs | 37 | 5 | 8 |
| `0b85838`, steps 46 and 53 on OTP 27, 20 times each | 90 to 175 | 40 | 4 (step 46: 3, step 53: 1) | 0 |
| changed, 24 files, a boot tried 4 times | up to 345, 8 hogs | 32 | 0 | 7 |
| changed, 41 files, a boot tried 10 times | 130 to 475, 8 hogs | 65 | 0 | 12 |
| changed, steps 46, 53, 96, 128, 155: 5 times on OTP 28, twice on 27 and 29 | 35 to 176, no hogs | 45 | 1 (`news_a_sends`) | 5, and the one before |

The five outcomes that failed on `0b85838`: step 53 (`timer_to_name`, `:lost`), step
138 twice (`:sys.get_state`, no link after 300 ms; `:timeout_value`), step 194 (idle
timeout before the mark), step 202 (two timeouts in the other order).

The last row in two parts: all six failures are of steps 96 (3) and 128 (3), started
while the machine had no local ports left, when `two/5` and `three/4` did not yet know a
failed connection. The 30 runs that ended after that was added (step 96: 6, step 128: 6)
all passed; the shortage was over by then as well, so they do not show that it
would be survived. Step 83 failed twice in the same minutes, and passed twice after.

Not done: the 10, 5 and 5 runs of every file that were planned. The matrix was not
run. The replays (`priv/replay`) have limits of their own, not looked at under load.

`lib/` was not changed. `GlaPlus.NodeRestarts.start_peer/1` leaves `:peer` its 15 s;
a `wait_boot:` of a minute there would make `two/5` and `three/4` almost unnecessary,
and would help the users of `TwoNodes` too.
(A later commit gave it that minute.)

`PARTS=4 scripts/check.sh` at the end: 679 passed in 381 s (load 11 to 32). The same
at a load of 200 to 300, before the last changes: 662 passed, 17 failed, all for
time (nodes that did not boot, ExUnit's 60 s, `replay_launcher`, step 77).

### After a review of the first commit

The review found retries that were decided by the outcome, and expectations that
proved less than before. The text and the tables above describe the tests as they
are now; the runs above are those of the first commit. After the second commit the 21
test files that it touches ran three times on OTP 28 and once on 27 and 29, with
`--include full` (`:upstream` for five of them), load 15 to 82 and no hogs. 100 of 105
runs passed, and no run on real nodes had to be made again. The five:

- four `:upstream` files on OTP 27 (steps 33, 43, 47, 56) could not load the projects'
  modules: `_gla/upstream` and `_gla/mutants` are one per checkout, and OTP 28 had compiled
  them. With directories of their own all four passed.
- the new `test/real_runs_test.exs` on OTP 29: its own stall relied on two timers 30 ms
  apart, which come later than that at a load of 50. It has 300 ms now, and passed three
  times on each OTP.

`PARTS=4 scripts/check.sh` after it: 683 passed, 0 failed, 323 s (load 6 to 13).

### A nodedown that is late on every machine

The runs that need the name server to hear of a nodedown late (step 83, the three
`late_...`; step 96, two tests) had 300,000 monitors over the connection, whose DOWNs
come before the nodedown. That is a race between the DOWNs and the registrar. On a
quiet machine step 83 once missed it in 10 of 10 runs: `stuck` was not seen, and the
test failed. 20 runs each on OTP 28, the runs with the wanted order (`report` is the
test of step 155, "a report can come before the server's own nodedown"):

| what delays the nodedown | machine | step 83, partition | step 96, late | step 155, report | s per run |
|---|---|---|---|---|---|
| 300,000 monitors | quiet, load 3 to 5 | 18 | 12 | 15 | 1 to 2 |
| 1,000,000 | quiet, load 4 to 5 | 19 | 20 | 20 | 3 to 5 |
| 3,000,000 | quiet, load 4 to 7 | 20 | 20 | 17 | 9 to 10 |
| 300,000 monitors | `check.sh` beside it, load 11 to 16 | 18 | 15 | 17 | 2 to 3 |
| 1,000,000 | the same, load 14 to 16 | 20 | 18 | 19 | 4 to 6 |
| 3,000,000 | the same, load 9 to 16 | 18 | 19 | 19 | 13 to 14 |
| held | quiet, load 4 to 5 | 20 | 20 | | 1.7 to 1.8 |
| held | `check.sh` beside it, load 5 to 14 | 20 | 20 | | 1.8 to 1.9 |

More monitors do not make it certain: in a traced miss with 1,000,000 the nodedown came
18 ms after the DOWN of the name, and the registrar asked 23 ms after it. So the nodedown is
held (`test/fixtures/late_nodedown.ex`): another process hears of nodes in the name
server's place, and gives it the nodedown when it has got the registrar's `get_known`.
The registrar is stopped for that moment, so that what the new connection brings comes
after the nodedown, as it always does. With three nodes the third one's report of the lost
connection makes the name server forget the node too; that name server is suspended
for the same time. The fixture says whether the registrar had asked; a run in which
it had not is made again and counted. The assertions are the same as before. Held, the two
other challengers of step 83 gave `stuck` in 20 of 20 as well, and all four in 20 of 20
on OTP 27 and 29.

The hold only fixes an order that real nodes give by themselves, as the monitors show.
The test of step 155 is about such an order, so nothing is held there: it takes 300,000
monitors for the first 4 tries, 1,000,000 for the next 6 and 3,000,000 for the last 10.
Step 92's `Fix.HlTwo` (`:upstream`, 60,000 monitors, one of 3 runs had to show it) uses
the hold too: 20 of 20 for each of its two functions on OTP 28. Steps 124, 126 and
128 use many monitors as well, but want only that each run is one of the model's.

The tests themselves, as `mix test` runs, one after the other on a quiet machine (load 3 to
8), no run with a nodedown that was not held:

| tests | OTP 28 | OTP 27 | OTP 29 |
|---|---|---|---|
| step 83, the three `late_...` (6 s) | 20 of 20 | 5 of 5 | 5 of 5 |
| step 96, the two late challengers (34 s) | 20 of 20 | 5 of 5 | 5 of 5 |
| step 155, the report (2 to 5 s) | 5 of 5 | 5 of 5 | 5 of 5 |
| step 92, the two on real nodes with `Fix.HlTwo` | 3 of 3 | | |

Step 92 has a test that fails, with this change and without it: "a third node
disconnecting from the owner can start a second child" (the model only, `:upstream`) finds
its counterexample, but the ends of the runs are not known (`terminals` is nil) after 310 s.
It was not looked into.

`PARTS=4 scripts/check.sh` twice in a row after it: 708 passed, 0 failed, 306 s and 301 s
(load 5 to 8).

## Steps 211 to 213 and the merge of `codex/pools-next`: validation

Merged in this order: step 213 (`f71fe67`), GPT's `codex/pools-next`
(`508679d`), step 212 (`a3357c3`, `439812a`), step 211 (`89ce579`,
`82ba279`, `98e7479`) with `1fbd90d` (a node has 60 s to boot).

Before each merge, on a quiet machine:

- Step 213: `PARTS=4 scripts/check.sh` 687 passed; the new file and step
  206 in full, 285 passed; `compare_checks.sh` against `0b85838`, 104
  checks, 0 different.
- `codex/pools-next` on step 213: `check.sh` 694 passed; its own tests and
  steps 60, 93, 136, 137, 145, 210, 213 in full, 509 passed; full-tier
  `compare_checks.sh` against `f71fe67`: 600 checks, 36 different (the
  generated programs `grown_*` and `fuzz_race_*`, trace and states only),
  none only before or only after. A read-only review found nothing against
  the merge; what it found for later is in the list below.
- Step 212 on that: its tests and step 205's in full, 33 passed.
- Step 211 on all of it: `check.sh` 708 passed, twice in a row.

`scripts/matrix.sh` on `98e7479`, alone: 2,742 passed on OTP 27, 2,744 on
OTP 28, 2,743 and 1 failed on OTP 29, in 945, 930 and 895 s.

The failure on OTP 29, step 126 "does not wait for the dead process's
last message": `ThreeNodes.run/4` raised before the functions ran, "the
nodes have the links [[:b, :c], [:a, :c], [:a]], not [[:b, :c], [:a, :c],
[:a, :b]]". A link that was made was gone when the harness looked; that
`:global` ended it as an overlap while the mesh formed is a reading, not
traced. `ce7c7b5`: the harness connects and syncs up to five times, 200
ms apart, before the functions start, and raises as before if the links
are still not the ones asked for. Steps 126, 96 and 155 after it: 77
passed on each of the three pairs. The matrix was not run again.

Open:

- Step 92, "a third node disconnecting from the owner can start a second
  child" (`:upstream`, in no gate) fails: the counterexample is found, the
  search that collects the ends does not finish within 300 s, so
  `terminals` is nil. It fails the same way at `e0443fe` and at `0b85838`,
  so it is older than this batch; where it started is not known.
- Step 96 `news_a_sends`, once on OTP 28 while the machine had no local
  ports left: all three processes waited. The model lets a connection
  that `send/2` asks for succeed whenever the node can be reached; one
  that fails for want of a port is outside it. The test does not accept
  the run.
- Step 128, the outcome outside the model: 0 of 400 more runs.
- From the review of `codex/pools-next`: `mix gla.diff` says INCOMPLETE
  (status 2) where the model deadlocks or crashes and the BEAM returns;
  an exception in the middle of a sweep gives status 3 after a DIFFERENT;
  a direct spawn option with a known key and a bad value is unsupported
  where a start's `spawn_opt:` gives badarg (step 210); a follow-up search
  that times out leaves its session open with `GLA_SHARE_TLC=1`; step 60
  does not print its seed when it fails.

## Step 214: calls, replies, requests, stops, names and timers of two reviews

Findings of the second round of reviews of `90c1491` (OPUS 2A1, 2A2, 2A8, 2A10,
2A11, 2B3, 2B6; ASTRA 6, 8 to 12). Each was run in the model and on the BEAM, and
held. The tests compute what the BEAM gives and compare all outcomes:
`test/step214_calls_test.exs`, `step214_replies_test.exs`, `step214_nodes_test.exs`.

**A term that names no server (2A1, 2A11).** 25 ways to use a server (`GenServer`,
`:gen_server`, `:gen_statem`, `Agent`, `Supervisor`, `DynamicSupervisor`, `:sys`; calls,
casts, stops) with 22 terms on one node and 25 on two. On the BEAM there are two rules,
and the model had neither (`:noproc`, or nil):

| term | `GenServer`, `Agent`, supervisors | `:gen_server.call` | `:gen_statem.call`, `:gen_*.stop`, `:sys.terminate` |
|---|---|---|---|
| `{:ok, pid}`, `"x"`, 1, `[]`, `%{}`, a ref, `{:s, 1}` | error `:function_clause` | exit `{{:function_clause, stack}, mfa}` | error `:function_clause` |
| `{x, node()}`, `x` no atom | error `:function_clause` | as `x` | as `x` |
| `{"x", other}`, a node without a name | error `:function_clause` | exit `:nodedown` | exit `:nodedown` |
| `{"x", other}`, a node with a name | error `:function_clause` | exit `{{:badarg, stack}, mfa}` | error `:badarg` |
| `{:s, unknown}` | call: `:nodedown`; whereis: the term; stop: `:nodedown`, on a node without a name error `:badarg` | exit `:nodedown` | exit `:nodedown` |

`{:s, :nonode@nohost}` on a node with a name is a node that is not there, for monitors
too. `Process.send/3` with `:noconnect` to a node that is not there is `:noconnect`.
`:gen_server.send_request/2` still takes only a pid or a registered name and stops the
check otherwise.

**A call that is answered by hand (2A2, ASTRA 9).** A reply is the message `{tag, reply}`,
whoever sends it. The model waited for a reply of `reply/2` or a return. It now takes a
sent one as well, also through the alias in the tag of a call with a finite timeout, from
a third process and from another node. What comes behind it stays in the mailbox; through
the alias it is a race, with both outcomes.

**`reply/2` to what is no pid (2B6).** 21 forms of `from`: `gen:reply/2` sends to
whatever is in front, inside a catch, and to the alias in the tag whatever is in front of
that. Only a term that is no pair is a `:function_clause`. In an action of a
`:gen_statem` a `from` without a pid is `:bad_action_from_state_function`, which was
unsupported. A `:"$gen_call"` message with such a `from` to a GenServer still stops the
check when it is answered.

**Requests (ASTRA 10, 11).** `send_request/2` makes its monitor with
`alias: :demonitor`, as OTP does. So the alias ends with the answer, with `demonitor/1`,
with the `DOWN` and with the timeout of `receive_response/2`, but not with that of
`wait_response/2`. The timeout no longer deletes `{ref, :ok}`, which is what a stop
that gave up has to delete.

**Stops (2A8, 2B3).** `:sys.terminate/2,3` has its timeout on one node too (5 s without
one). A stop of the caller itself exits with `:calling_self`: 13 forms. One differs
between releases: `:gen_server.stop(self(), :calling_self, timeout)` takes the exit for
the server's and waits for its end on OTP 28 and 29 (`:timeout`, or for ever), and exits
with `:calling_self` on OTP 27. The model asks which OTP it runs on.

**`demonitor(ref, [:info])` of a name (2A10).** `false` while there is no connection to
the node, and the monitor is gone, with no `DOWN`. A monitor of a pid gives `true`. The
documentation says `false` means that the monitor was not found, so a caller that takes
it for "the DOWN message is in the mailbox" and waits for that waits for ever. Real nodes
of OTP 27, 28 and 29 all do it (`demonitor` in `bif.c` looks the node up among those that
are connected). The model has the outcomes of a connection that is faster than
`demonitor/2`, and of a `DOWN` that is, too; real nodes have not shown them.

**References of another node (ASTRA 8).** `read_timer` and `cancel_timer` give `false`,
also with `info: false`, and the timer goes on. `demonitor` is a `:badarg` (it was `true`).

**Atoms (ASTRA 6, 12).** The kernel's mark for "nothing" was `:"$none"`. It is a record
that no term is now (`NoneT`). Eight atoms with a dollar sign are tested as names, states,
messages and results.

Limits:

- `Process.send/3` with `:noconnect` right after a plain send to the same unreachable node
  is `:ok` on the BEAM while the attempt to connect goes on. In the model the attempt fails
  at once, so it is `:noconnect`.
- The tag in the `:system` message of a stop with a finite timeout is `[:alias | ref]` on
  the BEAM and `ref` in the model. Only a process that is no OTP process and takes that
  message apart can tell.
- `NoWaitCycle` takes a server that has the call in its callback for the one that owes
  the answer. A program in which it hands the tag to another process, and that one
  answers by hand while the server calls the caller, can be reported wrongly (until
  step 217). With `GenServer.reply/2` in the program the check was off at this step.

Validation. On the kernel before the step, 60 of the 152 tests of `step214_calls`, 156 of
the 158 of `step214_replies` (cases share runs of TLC, and one that stops a check fails
the others of its run) and 8 of the 10 test groups of that time of `step214_nodes` fail.
The three files on OTP 27 and OTP 29: 324 passed on each. The 119 other test files that
use an operation of this step, and these three, full tier on OTP 28: 2,272 passed.
`PARTS=4 scripts/check.sh`: 727 passed. `scripts/compare_checks.sh` against `90f5605`:
104 checks, 3 different, all only in the line numbers of `prelude.ex` in the trace and
the states. The whole matrix was not run.

## Step 215: what is a step, and what a call from outside finds

From two reviews (OPUS 2A3, 2A4, 2A9, 2A12, 2A14; ASTRA 3, 13, 16). All
of them held. The BEAM sides below gave the same on Elixir 1.19.7 / OTP
27.3.4.21, 1.20.5 / 28.5.0.11 and 1.21.0-rc.0 / 29.2.1.

### Two lookups in one step (OPUS 2A3)

One process has the names a and b in turn, never both. Code that looks
both up can find it under both on the BEAM, because it moves between the
two lookups. 199 ways to write the two lookups were run on the BEAM (all
of them find it under both) and on the model. Before, the model found it
in 141, was an "exhaustive" pass without it in 44, and stopped or gave a
false counterexample in 14. Now it finds it in 192; 7 stop the check, each
for something else in it (`Regex.replace` within the integer bound, a
protocol of the scenario, an `Enumerable` struct, `:gb_trees`,
`MapSet.filter`, `String.replace` with a function).

| How the lookup is reached | before | now |
|---|---|---|
| `fn n -> Process.whereis(n) end` at the call, a local capture at the call, `apply/2,3`, `spawn/3`, `Task.async(m, f, a)`, comprehensions, plain recursion, inside `try` | both outcomes | both |
| `&Mod.fun/1`, `&Process.whereis/1` inside a function given to `Task.async`, `Agent.get`, `Agent.update`, `Agent.get_and_update` | one step | both |
| the same given to `Enum.filter`, `split_with`, `take_while`, `Stream.map`, `get_in`, `Map.new` inside a `fn` | one step | both |
| a closure bound before and used in the function of a task | one step | both |
| a closure in a tuple, an improper list, the key of a map; from the process dictionary; from a private table | one step in a recursive function | both |
| a capture in a map that is a constant (`%{f: &M.f/1}`, a module attribute) | unsupported | both |
| a capture of a function that takes a function (`&Enum.map/2`, `&M.looks/1`), a list of captures | one step | both |
| a function that returns a function that returns the capture | one step | both |
| a recursive function called with `apply/3` or `m.f(...)`, m a variable | one step | both |
| `Stream.repeatedly`, `resource`, `unfold`, a stream made from a closure that another function was given | one step | both |
| the function given to `Enum.sort`, `Map.update`, `Map.merge/3` inside another closure | one step | both |
| a function that captures itself (`&M.looks/1` in `looks/1`), `try` with recursion inside a closure, `Task.async_stream` with a capture | unsupported | both |
| `&m.fun/1`, m a variable | false counterexample (2A12) | both |

The rule. Code is cut into steps if it has something that ends a step,
in itself or in anything it can reach. Something that ends a step: what
others can see or change (sends, calls, monitors, links, starts, names,
`Process.info/2`, `:persistent_term`, `GlaPlus.Model.choose/1`, with `shared_ets` the uses
of tables). What code can reach is now:

1. what it calls, and what the functions it names call: local captures,
   `&Mod.fun/1` alone or inside a constant tuple, list or map,
   `Function.capture/3`, a computed module or name;
2. what it is given. Code that calls a closure it did not write (from an
   argument, a captured variable, a term, a result), however far down, is
   compiled in both forms in a program that has closures with effects. At
   the call the arguments decide: does one of them hold such a closure,
   at any depth of tuples, lists (improper too), maps (keys too) and
   captured variables?
3. what it reads. Code that calls a closure and reads the process
   dictionary or a table can get one that nothing at the call shows: it
   always runs in steps, in such a program.

A closure that is a name is a closure like any other: compiled in both
forms, with a body that is the call.

Where no step can be made (a closure that an operator of the model calls
in one go), a lookup is read together with what surrounds it, and the
pass says that it is not exhaustive, as for several uses of a shared
table. None of the forms gets there. That the message appears was tried
with a compiler in which the lookups are no effects.

### The links of the caller, and other reads (OPUS 2A9)

`Process.info(self(), :links)` was read together with the next read: a
linked process that ends in between was not seen. It is a step now. On
the BEAM two such reads differ in 807 of 2,000 tries (a process that ends
at some moment while its links are read in pairs), through
`Enum.map` in 904, in a recursive function in 765. Two
`:erlang.process_info/2` written one after the other in one function
never differed (0 of 20,000): the model has that outcome too.

| Read | a step before | now |
|---|---|---|
| `Process.whereis/1`, `:erlang.whereis/1`, `GenServer.whereis/1` | not everywhere (above) | yes |
| `Process.info(pid, :registered_name)` | only beside another effect | yes |
| `Process.info(self(), :links)` | no | yes |
| `Process.info(self(), :trap_exit)` | no | no need: only the process itself changes it |
| `Process.info/2` with `:links` of another process, `:monitors`, `:monitored_by`, `:messages`, `:message_queue_len`, `:status`; `Process.registered/0` | unsupported | unsupported |
| `Process.alive?/1`, `:erlang.is_process_alive/1`, `Node.list/0,1`, `:global.whereis_name/1`, `Registry.lookup/2`, `:persistent_term.get` | yes | yes |
| `:ets` reads, `:ets.info`, `:ets.whereis` | yes, with `shared_ets` | yes, with `shared_ets` |
| `Application.get_env` | constant: `put_env` is unsupported | the same |
| the clock | time passes only between steps: two readings in one step are equal | the same |

The last row is a limit: code that depends on two readings in a row being
different is not explored.

### Private functions (OPUS 2A4, ASTRA 3)

A call from outside a module finds its exported functions only. The model
took any function.

| Private function reached by | BEAM | before | now |
|---|---|---|---|
| `Mod.f(x)`, `apply(Mod, :f, [x])`, `(&Mod.f/1).(x)`, `m.f(x)`, `Enum.map(l, &Mod.f/1)` | `UndefinedFunctionError`, after the arguments | ran | as the BEAM |
| `spawn/3`, `spawn_link/3`, `spawn_monitor/3` | the process ends with `:undef` | ran | as the BEAM |
| `handle_continue/2` | the server ends with `:undef` | ran | as the BEAM |
| `handle_call/3`, `handle_cast/2` | the server ends with `:undef` | ran | as the BEAM |
| `handle_info/2` | the message is logged and dropped | ran | as the BEAM |
| `terminate/2`, `terminate/3` of a `:gen_statem` | not called | ran | as the BEAM |
| `GenServer.start/2` with private `init/1` | `{:error, {:undef, _}}` | ran | as the BEAM |
| `Task.async(Mod, :f, [x])`, `Agent.get(a, Mod, :f, [])`, `apply/3` with the arguments in a variable | `:undef` in the process making the call | unsupported | as the BEAM |

The last two rows were unsupported in step 215 itself. The follow-up
(`test/private_mfa_test.exs`) checks the target's module, name and arity
against the private definitions, including unused ones that Elixir keeps
only in debug information. A private `init/1` fails in the child, so the
caller sees the usual startup error. A function absent from the module
still stops the check, including when captured.

Elixir 1.21 looks up the parent's error handler for a field in a Task
crash report. When the model skips the logger, it skips that lookup too.

### Captures from values, named funs (OPUS 2A12, 2A14)

`Function.capture/3` and `&m.fun/1` gave a tuple: `is_function/1` was
false, a comparison with `&Mod.fun/1` false, a call a `BadFunctionError`.
Now it is the function, chosen by the values among those of the scenario
(as for a computed call), equal to the capture that is written out;
`badarg` for what is no module, name or arity. A module or function that
is not among them stops the check there.

Erlang's `fun G(N) -> G(N - 1) end` called the module's function of the
same name, or stopped the check if there was none. Inside the fun the
name is now the fun.

### Units and `function_exported?/3` (ASTRA 13, 16)

`<<r::binary-unit(16)>>` matches only a multiple of 16 bits, and building
with one is `badarg` otherwise. The unit was dropped where the segment
takes the whole rest. `function_exported?/3` with a name, module or arity
of the wrong type raises `ArgumentError`; it was `false`.

### Cost and tests

`compare_checks.sh` against `90c1491`, the default list: 104 checks, no
verdict changed, 7,003 distinct states on both sides. With
`GLA_TIER=full`: 600 checks, no verdict changed, 1,372,313 distinct states
before and 1,372,550 now. 53 results differ:

- 36 in the directory of the run only (`grown_*`, `fuzz_race_*`);
- 9 in the numbers of generated names only (`three_nodes_global_*`,
  `pg_mon_watch_late`): there is more generated code before them;
- 8 in the counts of states, `node_steps_110_beside`, `doze`, `linked` and
  `linked_watched`, each with the steps apart and together: their code reads
  its links, now in a step (`linked` apart 212 -> 256, `doze` apart
  82 -> 118).

The generated code of the 600 checks is 10% larger in all, the median
check's 0.4%, that of tasks, supervisors and `:global` up to 69%: they call
functions they are given, in two forms now. TLC reads it all: the 13 checks
of steps 38 and 40, measured twice in turn, took 21.5 and 20.9 s before,
24.6 and 24.3 s now, with the same states. The times of the two long runs
cannot be compared, the machine had other work.

One expectation changed. Step 110's `doze` (a sleep after a read of the
links) had a first run in which `GlaDozeOk` failed, and was done again with
the steps apart. The read of the links is no longer in the step of the
sleep, so the steps stay together; both ends are found as before.

`GlaDozeOk` is still needed. Without `shared_ets` a look at the name of a
table is no step: `:ets.new/2` that finds the name taken, and then a sleep,
beside a process of the node that deletes its table. The new scenario
`doze_name` of step 110 has that: `GlaDozeOk` fails, and the check done
apart finds both ends.

After the rebase onto `34e9451` (step 214, `codex/tools-round`) the default
list against that commit: 104 checks, 3 different, in the numbers of
generated names only; 7,003 distinct states on both sides, TLC 112.9 s
before and 114.3 s now.

Tests: `test/step215_lookup_step_test.exs` (77; 60 fail on `90c1491`, the
other 17 are the forms that were right) and `test/step215_calls_test.exs`
(45; 43 fail there, a few of them, as `public_terminate` and `exported`,
only because they share a search with cases that were wrong). Each has its
BEAM side in the test.

Open, older than this step: the same look at a taken name is a gap without
`shared_ets`. Two attempts at `:ets.new(:t, [:named_table])` in a row, beside
a process that has the name and gives it up: "taken, then new" is not found,
in a pass that says it is exhaustive. With `shared_ets: true` it is found. On
the BEAM, beside a process that makes and deletes the table all the time:
1,897 of 200,000. The rule is in `GlaLib.inc` (`EtsNew`).
## Step 216: laws, the VIEW and timers beside processes that never rest

Findings of two reviews of `90c1491` (OPUS 2B1, 2A5, 2B2, 2B5, 2A13; ASTRA 1,
4, 7, 20). All held. Each has a wrong and a right program in
`test/step216_laws_test.exs` and `test/step216_timers_test.exs`: 20 of the 25
tests fail on `90c1491`; the others are controls.

**2B1, timers.** `Fire`, `PgForget` and `RgForget` were enabled only while
nothing was on its way. Beside two nodes that talk for ever that is false once
a round, weak fairness then asks for nothing, and `eventually:` had a
counterexample in which a due timer never fires. Real nodes: 50 of 50 timers
came. The same with `async_signals:` (the `DOWN` for a process that was gone,
`LateDown`), with `clock: true` (`Tick`), for `:pg` and for `leads_to:`.

- They now need `Calm`, what a step of a process needs. No real run is lost:
  the guard is weaker, so runs are only added. The added ones are real: on two
  nodes, a timer started after another process said that the monitored one is
  dead came before its `DOWN` in 4 of 10 runs; on one node in 6 of 10 (the dead
  process had many links). `90c1491` had only the `DOWN` first.
- Weak fairness is enough then: `Calm` is false only while a death is being
  told, and a run has finitely many deaths.
- Not done: to count a timer as due in the fairness only. That leaves out the
  runs above, which a safety check needs too.
- The assumption that a timer waits for signals is gone from the result.
- `clock: :quiet`: time passes only when nobody can take a step, by
  definition. Beside processes that never rest it stands still, on one node
  too. That counterexample stays, and its reason and an assumption say so. To
  excuse such runs would make passes that say nothing.
- Cost: more states where a timer meets something on its way (`cuts` 81 to
  125, `after_death` 28 to 41, two nodes that talk 515 to 547).
  `compare_checks.sh` with the full tier against `90c1491`: 600 checks, 14
  different once the temporary directory in the paths is left out. 5 have more
  states (140 to 164, 60 to 72, 25 to 26, and the two below), 9 have more transitions into the same states.
  The verdict changed in 2: step 127's controls `timer` and `due` with a wrong
  kernel, which lost a run because a timer waited, and lose none now. TLC took
  1,006 s before and 915 s after, which is noise.

**ASTRA 1, the VIEW.** `last` is not in the VIEW, so a check that reads it can
miss a step to a state that was reached before in another way.

| Check | Reads | In the VIEW | |
|---|---|---|---|
| `:no_unexpected_messages` | `last` | no | fixed: its answer is in the view (`GlaLastView`) |
| TLA+ of `props:`, `properties:` | anything | not `last` | fixed: a module that has `last`, `vars`, `WF_` or `SF_` (or extends one) is checked without the VIEW |
| `Laws.answered`, `leads_to:` | `last` | yes | the small liveness check has no VIEW; the large one keeps the calls seen (`GlaLiveView`) |
| `resources_released`, `no_stale_routing`, `covers_operation` | `last'` in the step | yes | the result is kept in `gla_ops`, `gla_owned`, `gla_routes`, `gla_stale`, which `GlaMarkedView` has |
| `lifecycle:`, `node_steps` (`gla_far`) | `last'` in the step | yes | kept in variables of the view |
| no crash, no halt, wait cycles, deadlock, probes for ends, timers and `cover:` | `status`, `halt`, `frame`, `sys` | yes | |
| stray and leftover messages, dead pids, stale incarnations, supervision, `no_orphan_workers`, `one_outcome` | state | yes | |
| `sys.gnEx.ga`, `.gb` | | made the same in one phase | no check reads them; the guide tells `props:` not to read `gn*` |

Test-only rules of steps 187 and 188 read `last` under the VIEW as well. Step
187's now keeps its answer and holds. **Open:** one of step 188's, "after a
decision nobody connects the two before one of their servers is done", is
broken when its answer is kept, on `90c1491` too. Either the rule is too
strict or the `:global` model has a step too many. Not looked into; the test is
as it was, and shows less than its name says. (Settled in step 217: the
rule was too strict.)

**2A5, `no_orphan_workers`, `covers_workers`.** The last state of a dead owner
still gave it children: orphans passed, and workers that ended with it were
"dead children". A dead owner of the scenario owns nobody now. In
`invariants:` nothing is asked while its end is on its way, unread, or handled
in `terminate/2`. The example in the docs raised before `init/1` had returned.

**2B2, `no_stale_routing`.** An owner that got its key back stayed retired.

**2B5, ASTRA 7, ASTRA 4, `resources_released`.** The message of a timer has the
timer's reference beside it in such a check, so an equal message is another
one; the reason names the step of the right one. References are found in the
value of a reply and in what a function has kept.

**ASTRA 20.** A user's property named `no_orphan_workers` was taken for the law.
The other lookups of laws by name ask for the module too.

**2A13, `GlaPlus.Node.stop/1`.** In the model the link is gone when it returns.
On real nodes a send with `:noconnect` still said `:ok` in 5 of 6 runs. The
result now lists that whenever the code stops a node (before: three nodes
only). Code that waits for `{:nodedown, node}` first gave the same in both, 6
of 6. The lag itself is not modelled.

Limits: a worker with a loop of its own that takes its owner's `EXIT` and then
some steps to end is an orphan in `invariants:` meanwhile; fairness of the
`:global` exchange still depends on locks that are free only at moments.

## Step 217. Wait cycles that somebody can answer, two controls, large integers

**`NoWaitCycle`.** A server gives the tag of its call to a helper and calls the
caller back; the helper's `send(pid, {tag, reply})` ends the cycle. The check
had a counterexample there. The kernel reports a cycle at once only if no process
outside it has a tag of its calls, or can get one (terms of frames, state,
dictionary, tables, mailbox, messages, timers, `:persistent_term`, `Registry`).
Any other cycle is an open question, and the search goes on. If it finds nothing
else, a second search prints the steps from such states; the states with no way to
an answer are deadlocks (a helper that keeps the tag and loops for ever), and a
third search finds the run to the first.

The first version (`74b65ab`) searched for an answer from the one state that
failed, then searched all again without the states of that path.

| Scenario | `74b65ab` | Now |
|---|---|---|
| helper answers | pass, 3 runs of TLC, 3 s | pass, 2 runs, 2 s |
| ... beside a client of 5 steps | pass, 25 runs, 29 s | pass, 2 runs, 3 s |
| ... beside a client of 20 steps | inconclusive, 85 runs, 120 s | pass, 2 runs, 4 s |
| ... its answer comes after another cycle is over | inconclusive, 120 s | pass, 2 runs, 52 s |
| real deadlock beside three clients of 100 steps | inconclusive, 100 s | counterexample, 2 s |
| helper waits for a timer that `max_timer_fires: 0` keeps | counterexample | inconclusive, says why |

(One run each; `timeout:` was 120 s, and 100 s for the deadlock.) Limits: the second search prints
about 10 KB a step and gives up after 30,000 steps (inconclusive). A random
search does not ask the second question. A tag that an outside process could
read with `Process.info/2` or `:sys.get_state/1` from a process of the cycle is
not looked for. The first version of step 217 still disabled the check for `GenServer.reply/2`.

**Step 188's rule was too strict; the model was right.** In the run both servers
have applied the names and told their lockers. The link goes, the `DOWN` takes
the winner's row away before the `nodedown` is handled, and a locker that deletes
its lock connects the nodes again (`resolved/5` sends `cancel`, the locker runs
`delete_global_lock`, a `gen_server:multi_call`). The rule took "no row of
the winner" for "has not applied". It now asks for `known` (`742df2b`). The
mutant without the decision still breaks it, and a second rule shows that the
step above is reached. On real nodes (`test/support/probes/global/applied_then_cut.exs`)
the row was gone before the `nodedown` was handled in all 60 runs, and a locker
connected the nodes with both servers held in front of it in 15 of 20 runs on
OTP 27, 15 of 20 on 28 and 11 of 20 on 29. In the others the locker waited for its
own server, which was held.

**Step 127's mutants `timer` and `due` lose nothing.** Since step 216 a timer, `:pg`
and `Registry` wait for `Calm` only, which does not look at messages between nodes.
So they commute with a send that goes first, and the mutated rule is equivalent.
With both the guard `~GlaSettles({})` and the clause of `gla_far.bad` left out, 36
generated programs and 24 grown ones had the ends of the steps apart. The guard
stays in the kernel: it costs a second search at times, and loses nothing. The two
tests stay as checks of the order. Two new mutants pass wrongly, as a control has
to: one without the `noproc` clause of `GlaFarOk`, one that looks at the nodes
ahead of a send that connects them.

**A named table takes its name for everybody.** Without `shared_ets` a claim, a
failed claim and `:ets.delete/1` of a named table were no steps, so a process
could not find the name taken once and free the next time. They end a step now,
for private tables too. Step 110's `doze_name` keeps both ends without a retry.
Cost, full tier of 25 test files that use tables: 574 checks, the same verdicts
and ends, 2 to 60 states more in about 40 of them.

**Integers outside TLC's range.** `:gen_server.receive_response/2` compares its
timeout with 4294967295, and the check stopped there. A comparison with such a
literal is now decided when the code is translated, since no integer of the model
reaches it. Arithmetic with one still stops the check.

## Steps 214 to 217 and the merges of the review round: validation

The round answered two reviews of `90c1491`. Merged, in this order:
`codex/tools-round` (`0f89538`), step 214, step 215, two fixes found by a review
of those steps, `codex/tools-followups` (`33743fd`), step 216 with a fix of its
view of TLA+ properties, three fixes after the first matrix, `codex/wait-cycle`,
`codex/reduction-controls` and step 217.

**First matrix, on `e0ed547`: 2, 1 and 3 failures.**

- Step 183, the kill on real nodes, on all three pairs. A kept client that is
  killed after it returned ends with that exit in the model's view; the script
  expected that since `9c95d4b`, and the runtime still gave what it had returned
  (`3bcdd9e`).
- `library_edges_test`, a full select batch, on OTP 27. Whether `:ets.select/3`
  ends a full batch over a hash table with `$end_of_table` depends on the bucket
  of the last row; it can differ on any release, in under 1% of runs. The test
  compares the rows and what follows (`98fd809`). The model always gives a
  continuation there: a gap, not listed among a result's assumptions.
- `replay_results_test`, twice, on OTP 29. `pg:join` of a scope that is not there
  exits with `{:update, ...}` on OTP 29 and `{:join_local, ...}` before; the model
  follows the running release (`61567ce`).

The new test files of the two merged branches had run on OTP 28 only before the
merge. New files run on all three pairs before a merge.

**Second matrix, on `e351038`:**

| Pair | Passed | Failed | Time |
|---|---|---|---|
| Elixir 1.19.7, OTP 27.3.4.21 | 3,322 | 0 | 1,043 s |
| Elixir 1.20.5, OTP 28.5.0.11 | 3,324 | 0 | 1,075 s |
| Elixir 1.21.0-rc.0, OTP 29.2.1 | 3,324 | 0 | 1,065 s |

The matrix on `98e7479` had 2,744 tests and took 930 s on OTP 28.

**Comparisons.** `codex/tools-round` against `90f5605`, full tier: 600 checks, no
verdict changed; 191 results that are no pass of a whole search have
`exhaustive: false` now (121 counterexamples, 42 inconclusive, 28 unsupported).
The comparisons of steps 215, 216 and 217 are in their sections.

**Open.**

- A single-node replay script still reports what a kept client returned when it
  is killed later.
- A random search can miss a helper that holds a tag and never answers.
  The follow-up for explicit replies keeps `NoWaitCycle` enabled after this round.
- A private function as `init/1`, in `apply/3` with the arguments in a variable,
  or given to `Task` or `Agent` stops the check where the BEAM gives `:undef`.
- `NoWaitCycle` is off in a program that uses `GenServer.reply/2`; a random
  search can miss a helper that holds a tag and never answers.
- The lag of `Node.stop/1` is an assumption, not a step.
- Enumerating all ends of the step 92 three-node cut still takes longer
  than 300 s on OTP 28. The counterexample test now checks the failing end
  directly (below).
- The unexpected result of step 128 was never recorded. It remains
  unexplained. The extra three-node control below tests one ordering that
  earlier trials did not show.

### Step 128 follow-up

When Alice unlinks and links again, the old exit can arrive before the
unlink, between the two calls or after the new link. In the middle case
Alice drops the exit and hears `:noproc` for the new link. The control
`relinks_after_down` keeps the link down until Alice receives a DOWN for
a fresh monitor of the dead worker. That puts the old exit before the
new link. The control allows both `{:shutdown, :noproc}` and
`{:none, :noproc}`. The original race still checks all three outcomes.

### Step 92 follow-up

For the three-node Highlander cut, `observe:` requested every terminal
observation. After finding a violation the checker started again with
`outcomes.cfg`. Most of the work came after the counterexample.

The test asks whether the owner and watcher both end with a live child.
It checks two laws at each end, in order. The first accepts either one
child or all six processes alive. The second requires one child. The test
requires the **second** law to fail. If the run had no child, or two
children but a missing supervisor, it would fail the first law instead.
The six live processes and the violation must now belong to the same run.
The separate three-node BEAM test and the model bounds are unchanged.

## The second batch of the review round: validation

Merged onto `b071497`: `codex/explicit-reply` (`2b1518e`), `codex/ets-kept`
(`8191908`), `codex/private-215` (`db428dd`), `codex/link-and-highlander`
without its last commit, and a fix of `NoWaitCycle`.

**`417cfc9` is reverted.** It was to keep behaviour (a table for the pairs of two
nodes, a guard ahead of the steps of a process that has nothing to do, an empty
mailbox as 0 in the view). With it the control of step 201, the VIEW alone
(`test/step201_fewer_states_test.exs:104`, fast tier), ends with a property error
where it ended with no error. It saved 8% of one search of step 92, which still
does not end.

**A reply tag in an exit reason** (`489816e`). A review of the merged tree found a
false `NoWaitCycle`: a helper outside the cycle gets the tag back as the reason of
a process that died (`init` that exits or stops, a call to a server that dies),
and replies. `GlaHas` now reads the reason of the dead process a caller or a
starter waits for, and `GlaComes` the reason on its way over a link. Twelve tests,
all failing on the kernel before; the four deadlocks among them stay
counterexamples.

**Comparison** against `b071497`, full tier: 610 checks, no verdict changed, 37
different (36 generated programs by their temporary path, one trace), 2 only after.

**Matrix on `489816e`:**

| Pair | Passed | Failed | Time |
|---|---|---|---|
| Elixir 1.19.7, OTP 27.3.4.21 | 3,372 | 0 | 1,024 s |
| Elixir 1.20.5, OTP 28.5.0.11 | 3,374 | 0 | 1,061 s |
| Elixir 1.21.0-rc.0, OTP 29.2.1 | 3,374 | 0 | 1,047 s |

**Open.**

- What a scan of a hash table ended with is kept for each key as long as the
  table lives: n keys scanned one at a time with limit 1 give 2^(n+1)+1 states
  where there were 3.
- A cycle that a process outside ends by killing a member is reported, now also
  in a program that uses `reply/2`.
- Step 92's search of all ends does not finish (6.3 million states and growing);
  it needs fewer interleavings of `:global`, not faster ones.
- Step 128's first failure stays unexplained: its result was not recorded, and
  19,962 runs on real nodes gave no fourth outcome.

## The third batch of the review round: validation

Merged onto `69db867`: `codex/scan-cost` (`924b0f2`: the cuts during a resolver
of `:global`, the two reductions of the search for the ends, `ets_select:
:continuation`, step 76's timeout) and `6a4dd0d`.

**The first matrix, on `924b0f2`, had two failures on every pair**, both in the
full tier, which had not run before the merge: step 183's seed 50 was refused
for another reason, and step 187's mutant `not_busy` held. One cause, `997f040`:
`~GlaGather \/ ...` in `GnErase` is a disjunction of an action, and TLC makes a
successor for each part that is true, so an ordinary search generated some
steps twice and a seeded random search took other runs. `6a4dd0d` writes the
guard as `IF`; `three_nodes_global_heal` generates 294,092 states again (it was
294,614), `three_nodes_global_pair_wait` 1,296,811 (1,305,019). `main` was put
back to `69db867` meanwhile. A branch that changes the kernel runs the full
tier before it is merged.

**Comparison** against `69db867`, full tier: 612 checks; `global_races_resolver`
goes from unsupported to a counterexample of `NoCrash`, as the branch says; the
other differences are the two new fields of `sys` in the states of traces, and
temporary paths.

**Matrix on `6a4dd0d`:**

| Pair | Passed | Failed | Time |
|---|---|---|---|
| Elixir 1.19.7, OTP 27.3.4.21 | 3,378 | 1 | 1,025 s |
| Elixir 1.20.5, OTP 28.5.0.11 | 3,381 | 0 | 1,146 s |
| Elixir 1.21.0-rc.0, OTP 29.2.1 | 3,381 | 0 | 1,145 s |

The one failure is `test/step167_pg_monitor_test.exs:125`, a race on real nodes
(`{2, false}` where the test wants `{2, true}`): the file then passed four times
of four on that pair. It failed once on `90c1491` as well. Open: hold the
moment, as step 211 did for the others.

**Open.** The request of an rpc to a resolver is no message of its own, and the
answer of a resolver is dropped once either end gives up the exchange; both are
in the notes above and not among a result's assumptions. Step 92's search of all
ends still does not finish.

## Step 218: the order of two joins in one `:pg` update

`test/step167_pg_monitor_test.exs`, "two changes that are watched in one update
from another node: refused", wanted `{2, true}` of one run on real nodes and got
`{2, false}` now and then. Bob joins `[self(), other]` in one call; the result is
how many processes alice's monitor is told of, and whether bob is the first.

**Both are legal, and both are one message with both processes.** What differs is
the way bob's scope tells alice's:

- It knows her scope when he joins: it sends `{join, Peer, Group, Pids}` (OTP 29:
  an `update`) with the list as it is. `{2, true}`.
- It does not know her scope yet: nothing is sent for the join. It answers her
  scope's `discover` later with all its members. In OTP 27 and 28 `all_local_pids/1`
  of `pg.erl` folds over a map with the pids as keys and puts each in front, so
  the two come in the other order: `{2, false}`. OTP 29 (`data_publisher.erl`) keeps
  the members by group, in their order, and sends that: `{2, true}`.

Bob joins when alice's `:ready` has come. That message and those of the scopes
have different senders, so nothing orders them. If his function starts late,
`:ready` is there already and he joins before the scopes have met. Counts of
`{2, false}` on real nodes, at a load of 5 to 75:

| program | OTP 27.3.4.21 | OTP 28.5.0.11 | OTP 29.2.1 |
|---|---|---|---|
| as the test had it | 3 of 300 | 0 of 300 | 0 of 300 |
| bob starts 100 ms late | 40 of 40 | 40 of 40 | 0 of 40 |
| `watch_two_known`: the scopes know each other | 0 of 50 | 0 of 50 | 0 of 50 |
| `watch_two_late`: they meet after the join | 50 of 50 | 50 of 50 | 0 of 50 |

**The model has neither.** What is refused is the check: `PgChanges` stops it as
unsupported when a monitor is to be told of more than one change of an update,
since it does not say in which order they are. The two real orders are the reason
for that, and the refusal is asserted as before.

**The test** ran the program once and wanted one order. It now runs one program for
each case, with the moment held. In `watch_two_known` bob joins when his scope has
told him of a member of hers. In `watch_two_late` he has joined before her scope
starts, and his is suspended (`:sys.suspend/2`) until she has subscribed, so that
she is told and does not find both in the snapshot. No time is involved and no
run is made again. The second expects `{2, false}` up to OTP 28, `{2, true}` from 29.

| before | after | why |
|---|---|---|
| `{2, true}` in one run of `watch_two` | `{2, true}` in `watch_two_known`; `{2, false}` (OTP 29: `{2, true}`) in `watch_two_late` | the order was left to chance |

**Open: a gap in the model.** `:pg.get_members/2` (and the snapshot of a monitor)
has the same two orders, and there nothing is refused. Bob joins `[self(), other]`
and then alice's scope starts; when it has heard of them, she reads the group.
The check passes, exhaustive, with bob first. Real nodes have `other` first in 20 of
20 on OTP 27 and 28, and bob in 20 of 20 on 29. `PgMerge` keeps the order of the
owner's joins (field 4 of an entry of `sys.pg`). On OTP 27 and 28 the first news of a
peer after a link or a start would have to bring the members of each group in any
order (the BEAM has them by descending pid up to 32 processes, the order of a small
map, and in that of a hash above), and the news of a join as now.
The kernel was not changed.

### Other runs on real nodes that nothing holds

Looked for again in the files that are not `:upstream`: one outcome is asserted of
real nodes, and a time decides. By reading; none of them is known to have failed for
this. Not changed.

| where | what has to be in time |
|---|---|
| step 119, `asks_moving` and `asks_restarted` | a call to the other node is answered within 100 ms; if not, it is a `:timeout` with counts that the lists do not have |
| step 140, `give_up_and_cut` with `late_reply` | the request of a `multi_call` of 50 ms is there before the link is cut |
| step 138, `give_up_and_cut` with `late_ack`, and `:sys.get_state` that timed out | the same, 50 ms |
| step 216, `Pool.real/2` with `:linked` (one node) | a linked worker is gone within 20 ms of its pool |
| step 138, `shared_timeout` | 400 ms on each side; run alone (`:timing`) |
| steps 99 (2 s, 3 s), 140 (`erpc_one_late`, `leftover`, `everyone_in_time`: 1 s), 216 (`Live`: 5 s) | margins of a second and more |

The first four are worth holding, step 119 first. The rows of step 197 that end with
`:silence` after a second cannot fail for being late, but a message that comes
later than that would be missed.

### Validation

The file with `--include full`: 20 of 20 on Elixir 1.20.5 / OTP 28.5.0.11 (load up to
75), 10 of 10 on 1.19.7 / 27.3.4.21 and 10 of 10 on 1.21.0-rc.0 / 29.2.1; no run on real
nodes was made again. The test takes 3.3 s, 2.9 s before; the file 18 s, as before.
`PARTS=4 scripts/check.sh`: 816 passed, 0 failed, 386 s. The matrix was not run.

## Upstream-tagged tests after the review round

`SLOW=0 scripts/upstream.sh` is in no gate. After the review round it gave 240 passed,
19 failed on OTP 28.5.0.11, twice, with the same 19. Three causes.

**A process name taken from the users (17 tests of step 23).** A scenario refuses a
process name that is an identifier of `priv/tla`. `GnApplyLate` got a LET named
`own` in `68a8349` (step 183, 24 December, so before the review round), and
`GlaInherited` a parameter in `ccdf2b6`; step 23 has a client `:own`. Since
`68a8349` fourteen words had been taken this way, five of them in the round:

| taken since | words |
|---|---|
| step 183 to `90c1491` | `own` `owned` `held` `made` `now` `depth` `back` `at` `of` |
| the review round | `gifts` `heads` `expr` (`96835a1`), `erases` (`997f040`), `needed` (`8d8da18`) |

All have the prefix `gla_` now (names with an underscore are refused to users anyway).
The list of taken names is the one before `68a8349`, less four that were gone
already. `test/process_names_test.exs` pins it in the fast tier, both ways: `own` had
been free before and was taken again.

**17 calls inside each other (step 104, issue 32, no kill).** Bisected to `c7699f5`
(step 215). It is not a step too many, and not the steps of ETS names (`9ed6a59`),
which came later: the commit before those fails in the same way. By the rule of step 215, code
that calls a closure and reads a table always runs as process code in a program that
has closures with effects, so `Data.cluster_nodes/2`, called 16 calls deep in the
shard, has a return frame of its own.

| | bound 16 | bound 32 |
|---|---|---|
| `34e9451` (the parent) | pass | pass, 34,814 states, 11,123 distinct, depth 197 |
| `c7699f5` | inconclusive, "stack bound exceeded at rshard" | the same three numbers and the same outcome |

17 is enough. The scenario has `max_stack: 32` now, as those of steps 98, 101, 102, 111
and 125 have for the same code. The expectation is as before (pass, exhaustive, one
outcome). The slow tests of issue 32 share the bound; they were not run.

A scenario of a user that was just within the default of 16 can become inconclusive
in the same way; the message names the bound.

**Real nodes under load (step 98, `apart_conflict`).** No regression. The steps are at
moments of a real clock, and a reads 500 ms after b has begun to connect to c: on a
busy machine b's news is not there yet. Alone (load 13 to 17) it passed 5 of 5. Beside
busy processes (load 90 and more) it failed in every run, 6 on this tree and 4 on
`90c1491`. The ten tests on real nodes are `:timing` now, so the scripts run them after
the others, one by one. Their expectations are unchanged.

**Validation** (Elixir 1.20.5 / OTP 28.5.0.11). `SLOW=0 scripts/upstream.sh`: 259 passed,
0 failed, 787 s. `PARTS=4 scripts/check.sh`: 818 passed, 0 failed.
`scripts/compare_checks.sh` against `7be15e6`: 104 checks, 0 different. Step 186 (its
mutants name `gla_erases`) and `test/process_names_test.exs` in the full tier: 15
passed. The matrix and the slow upstream tests were not run.

## Step 219: the order of `:pg` members from another node

Step 218 left a check that passed, exhaustive, and was wrong: `:pg.get_members/2` of
a node that hears of a peer's members at once. Two more of the same kind were found
on the way, both about what a scope is told while the two have not met, or meet twice.

### What `pg.erl` does

OTP 27.3.4.21 and 28.5.0.11 have the same code. A scope that gets a `discover` answers
with `sync` and `all_local_pids/1`: a fold over the map `pid => {ref, groups}` that puts
each process in front of the list of its group. So the lists have the order of the map
turned round, whatever the order of the joins:

- up to 32 processes that are members of anything in the scope: the highest pid first;
- more than 32: the order of a hash of the pid, turned round;
- a process that joined twice is there twice, side by side.

The order of two pids of a node is that of their start until the numbers are used
again. A program cannot rely on that, and the kernel's `PidRank` (by declaration, for
`<` on pids) is no reason to. A join is sent as it is, to the scopes that have asked or
answered before.

In `sync_groups/5` the list of a group that is there already is replaced if it is not the
same, in front of all other members, and no monitor is told. That happens: two scopes
that hear of a new link (`nodeup`), or start at the same time, each ask by themselves
and once more when asked by a scope they do not know. The second answer can come after
a join that was sent as it is, and turns it.

OTP 29.2.1 (`data_publisher.erl`) keeps the members by group in the order of the joins and
sends that; a second answer changes nothing (`data_diff/2`).

### Real nodes and the model

One run each in the tests with the moment held (`:sys.suspend/2`, or an order of
messages), 5 of 5 before that on each release. A process is named by the order of the
start, so `[1, 0]` is the order of the pids. "Before" is the kernel of step 218, where
each `pass` was exhaustive.

| what alice sees of bob's node | OTP 27, 28 | OTP 29 | model before | model now, OTP 27 and 28 |
|---|---|---|---|---|
| `[0, 1]` in one join | `[1, 0]` | `[0, 1]` | pass, `[0, 1]` | both |
| 1 joins, then 0 (`[0, 1]` for bob) | `[1, 0]` | `[0, 1]` | pass, `[0, 1]` | both |
| each joins itself, 0 last | `[1, 0]` | `[0, 1]` | pass, `[0, 1]` | both |
| `[0, 1]`; 0 leaves and joins again | `[1, 0]` | `[0, 1]` | pass, `[0, 1]` | both |
| `[1, 2, 0]` in one join | `[2, 1, 0]` | `[1, 2, 0]` | pass, `[1, 2, 0]` | all six |
| two reads in a row | the same twice | the same twice | the same twice | the same twice |
| `[0, 1]` in one group, `[1, 0]` in another | `[1, 0]` in both | as joined | as joined | both, the same in the two groups |
| two other nodes read | `[1, 0]` on both | `[0, 1]` on both | not checked | both, the same on the two nodes |
| snapshot of `monitor/2`, `monitor_scope/1` | `[1, 0]` | `[0, 1]` | pass, `[0, 1]` | both |
| joined when the scopes had met | `[0, 1]` | `[0, 1]` | pass, `[0, 1]` | both |
| the same, and a second answer (link made again) | `[0, 1]`, then `[1, 0]` | `[0, 1]` twice | pass, `[0, 1]` twice | `[0, 1]` twice, turned between, `[1, 0]` twice |
| join message, one call | one, `[1, 0]` | one, `[0, 1]` | refused | one, both orders |
| two joins, two calls, the scopes have not met | one message, `[1, 0]` | one message, `[0, 1]` | pass, two messages | one message in both orders, or two |
| joins and leaves, the scopes have not met | nothing | nothing | pass, a join is told | nothing, or a join |
| 0, 1, 0 (joined twice) | `[1, 0, 0]` | `[0, 1, 0]` | refused | refused |
| 40 processes | neither order | as joined | | |

`get_local_members/2` is that of the joins on every release (the bob column of the tests). The
order of `which_groups/1` is that of an ETS table on every release: every order was
explored already (step 85).

The two rows about scopes that have not met are wrong passes on **every** release, OTP 29
included.

### The rule

- The first news after a link or a start of the reader's scope is an answer. On OTP 27
  and 28 it is in the queue without an order (`PgAnswer`), and the step that takes it
  (`PgDeliver`) has a successor for each order of the members that one node has in one
  group. `GlaOtp` decides.
- It is one order for the run: `sys.pg_order` keeps the pairs that were decided. Two groups, two
  readers and two reads cannot contradict each other, as on the BEAM. The set is closed,
  so three processes are never put in a circle.
- `PgSecond` is the second answer: at any time the members of one node, where they are not in
  the decided order, are replaced by those in order, in front of the others. In that order it
  has nothing to do, so it does not go round in circles. No monitor is told. It may never
  come, so it is in no fairness condition. When it can still come is not followed: a second
  answer is possible after any join. A program can so get a counterexample that needs a
  second answer later than real scopes give one.
- In programs that subscribe (`GlaPgWatched`, by the generated code), `pg_meet` says which of the
  news in a queue the other scope can have had before it heard of this one. They can be
  taken as one: one message for each group with those that joined, in every order of the
  groups, and nothing for one who has left again. A scope has heard of another for certain
  when it has had news of its members.

Why it is sound: the orders of the BEAM are a map's, and any order of a map is one of the
permutations. One order for the run is exact as long as at most 32 processes of a node are
members: a scope that goes over that changes from one order to the other. `max_spawns` is far
below that in every program here.

A choice is made only where one node has two members in one group. For all others the step has
the one successor it had: the orders are a set with one element, and `PgSecond` has none.

**Cost.** A factor of up to n! for n members of one node in one group, whether or not the program
reads the order. Alice reads the number of members only, bob has n in one join (OTP 28):

| members | scopes met late: states before | now | scopes there from the start: before | now |
|---|---|---|---|---|
| 1 | 624 / 204 | 624 / 204 | 7,918 / 1,760 | 7,918 / 1,760 |
| 2 | 1,436 / 404 | 2,029 / 564 | 23,147 / 4,616 | 55,983 / 10,440 |
| 3 | 3,260 / 804 | 9,985 / 2,404 | 63,292 / 11,464 | 335,057 / 52,904 |
| 4 | 7,308 / 1,604 | 76,515 / 16,324 | 165,229 / 27,432 | **no verdict**: over the 300 s that TLC has by default |
| 5 | 16,204 / 3,204 | 808,387 / 155,524 | 416,942 / 63,912 | not run |

(generated / distinct.) Five members told late took 280 s, where it was 4 s; four from
the start had a verdict in 16 s and have none now. Three in one
group are what fits, or the option below.

**`pg_order: :by_start`** (the default is `:any`) assumes one order for the answer of a scope: the last
started process first, as in every run on real nodes up to 32 members. The kernel takes the processes
of `Spares` in their order and never a second time, so `PidRank` is the order of the starts and
the state has nothing more to keep. The second answer and the meeting of the scopes are as with `:any`.
The result has it as an assumption and stays exhaustive: it is exact while no pid number of the node was
used again and at most 32 processes of the node are members in the scope. The kernel has no bound that
excludes more (`max_spawns` is free), so the text of the assumption says it. On OTP 29 there is no
assumption, and nothing changes. The same program:

| members | scopes met late | scopes there from the start |
|---|---|---|
| 1 | 624 / 204 | 7,918 / 1,760 |
| 2 | 1,436 / 404 | 42,987 / 8,072 |
| 3 | 3,260 / 804 | 117,212 / 20,104 |
| 4 | 7,308 / 1,604 | 305,005 / 48,168 (20 s) |
| 5 | 16,204 / 3,204 (2 s) | 767,278 / 112,296 (50 s) |

The first column is that of step 218 to the state. The second has 1.7 to 1.8 times as many distinct
states: that is the second answer.

Leaving the order open until somebody reads it would save the cases in which nobody
does. `get_members` is a read, so programs like this one would not gain. Not done.

**Still refused:** an update that takes two or more members out of watched groups. A `leave/3` of a list names
the processes in the order of its list, a link that ends in that of the group, and the
queue does not say which of the two it was.

**Still open, by reading only.** On OTP 27 and 28 a join can be lost for a monitor.
Bob's scope has a member, and hears of alice's from an answer of hers before it gets her
`discover`, which she sends right behind it. Another process that joins between the two is
told to her by itself. The answer to her `discover` then has both, and `sync_groups/5` replaces the
list without a message: the first one is never announced. On OTP 29 it is announced, after
the second. The model has the two in the order of the joins. The two messages are sent
one after the other by one function, and no way to hold the second was found, so it was not
seen on real nodes.

A replay does not follow a second answer, and says so.

Step 119 (below) still has a limit of time on real nodes, 10 s.

### Tests

`test/step219_pg_order_test.exs`, with `test/fixtures/pg_order.ex`. Each case compares one
run on real nodes with the exact outcome for the release, and all ends of the model with a list.
On the kernel of step 218 17 of the first 19 fail on OTP 28 (all but the group of one and the one
that runs on real nodes only), and 4 on OTP 29 (the two join messages, which were refused, and
the two about scopes that have not met).


Twelve more are about `pg_order:`, eleven of them runs of the model with `:by_start`.

| changed expectation | before | now | why |
|---|---|---|---|
| step 167, `watch_two` with `join_two` | refused | `{2, true}` and `{2, false}`, on OTP 29 `{2, true}` | modelled now; `scope_cut` stays refused |
| step 114, the actions of the random search | `PgDeliver` | `PgDeliver`, `PgSecond` | a new action |
| step 204, the kinds of step that are not certain | four | `pg_again` as well | the same action |
| `process_names_test.exs`, the names that the TLA+ takes | with `delta` | without | the rewritten `PgChanges` does not use it. The new operators take no name |

### Assertions that leaned on a time

The first four rows of the list at the end of step 218. The programs of steps 138 and 140 have two or
three more messages, in the model as well; the expectations of all four are as they were.

| where | before | now |
|---|---|---|
| step 140, `give_up_and_cut` with `late_reply` and `no_reply` | the request had to arrive within the 50 ms of the call | the server tells the caller that it has the request, and the caller cuts the link after that |
| step 138, `give_up_and_cut` with `late_ack` and `no_ack`; `:sys.get_state` | the same | the server is busy, so bob looks for the request in its mailbox and tells the caller (real nodes; in the model it is there when the time is up) |
| step 216, `Pool.real/2` | the worker had 20 ms to end after the pool | a worker that is linked to the pool is waited for without a limit. One that is not linked has to answer a call: nothing is sent to it when the pool ends |
| step 119, `asks_moving` and `asks_restarted` | 100 ms for an answer | 10 s on real nodes. **Not held** |

Step 119 is about a call that ends by its time because the request found nobody. No other
event says so, and an answer that comes later than the limit looks the same from the
caller's side. The limit is now a hundred times as long, in the fixture; a run in which the request is
lost takes 10 s. The model has its 100 ms as before.

### The comparison with step 218

`scripts/compare_checks.sh` with the full tier on OTP 28: 613 checks on both sides, 103
different. 61 of them differ in nothing but the two new parts of a state (`pg_order`, `pg_meet`).
The other 42:

| checks | what differs |
|---|---|
| 36, `fuzz_race_*` and `grown_*` | the temporary directory in the lines of a trace |
| `pg_mon_watch_late`, `pg_mon_duplicate` | the line numbers of `models/pg.ex`; states equal |
| `pg_mon_watch_cut`, `pg_mon_watch_stop` | 80 more generated, distinct and result equal: bob joins two groups before the scopes have met, and both can come as one answer. One group is watched, so that ends in states that were there |
| `pg_mon_watch_two` | refused before, two ends now |
| `pg_mon_scope_cut` | refused as before, 1,725 / 556 states and now 1,713 / 565 until then |

No other check has another number of states.

### Checks

OTP 28, full tier, the 38 files with `:pg` in them and those that use the changed fixtures: 556 of 557
passed; the one was step 204 (above), which passes since. The files of this step and of steps 114, 119,
138, 140, 167, 204 and 216: 173 passed on Elixir 1.19.7 with OTP 27, 174 on 1.21.0-rc.0 with OTP 29.
The changed tests with real nodes ten times on OTP 28: 27 passed each time.

With `pg_order:` and on top of the step before: those files on OTP 28 with the full tier 607 passed; the
file of this step 31 passed on each of the other two pairs; `scripts/check.sh` 823 passed. The default list
of `scripts/compare_checks.sh` has 104 checks, and 22 differ, in the two new parts of a state only.

## Steps 218 and 219 and what came with them: validation

Merged onto `1c4f52b`: the guides after the review round, step 218,
`codex/terminal-interleavings` (`8697c8f`), the names the kernel had taken from
users, and step 219.

**Matrix on `57ca73a`:**

| Pair | Passed | Failed | Time |
|---|---|---|---|
| Elixir 1.19.7, OTP 27.3.4.21 | 3,414 | 0 | 1,058 s |
| Elixir 1.20.5, OTP 28.5.0.11 | 3,416 | 0 | 1,470 s |
| Elixir 1.21.0-rc.0, OTP 29.2.1 | 3,416 | 0 | 1,093 s |

**The tests tagged `:upstream`** (`SLOW=0 scripts/upstream.sh`, OTP 28), which no
gate runs: 259 passed, 0 failed. They had 19 failures on `7be15e6`; a run of
them by hand belongs to the end of a round that changes the kernel.

**Open.** Step 119's limit of 10 s on real nodes; a join that a monitor of `:pg`
may never hear of on OTP 27 and 28 (read in `pg.erl`, not seen); the plain
words that the kernel took from users before step 183; `max_stack` of 16, which
code that calls a closure and reads a table reaches sooner since step 215;
step 92's search of all ends.

## Step 221: what a watcher is told, and replay with `async_signals: :all`

### `Laws.membership_consistent/4`

A process that follows a membership has a snapshot and the notifications after it. The law applies them in
their order. Once all is settled the sum is the membership; in every state no member is told as joined that the
watcher has, and none as left that it does not have. What the watcher wrote down and what the members are is
read by two functions of the user's. "Settled" is `GlaMembersSettled` in `priv/tla/GlaMembers.inc`, which is in
the generated module only with this law: the kernel and all other checks are as they were.

| program | model | BEAM |
|---|---|---|
| a registry asked for its members, and to be told in a second call | the join in between is lost | the same, with the registry suspended until both are in its mailbox |
| the calls the other way round | told in notification 1, and had it already | the same |
| both in one call | passes, also as `invariants:` | the join is told once |
| two nodes, the link goes and comes, the watcher does not ask again | the join while apart is not heard of | the same |
| ... it asks again at `nodeup` | told twice | the same, with the registry suspended while the link goes and comes |
| ... with a tag for each subscription | passes (94,445 states) | the news of the first subscription is dropped |
| `:pg.monitor/2` on one node | passes, with `ordered: :newest_first` too, and fails with `ordered: true` | the snapshot and what is told are the members |

The fifth row was meant to be the repair. The registry may not have heard of the lost connection when
the link is back, and still sends for the first subscription. The law found it.

The runs on real nodes wait for a message or a state, none for a time. Tests:
`test/step221_membership_law_test.exs`.

### Replay with `async_signals: :all`

`Replay.script/3` refused such a counterexample, for three reasons. The states of the trace were kept for scenarios with
`nodes:` only. The script for one node takes whole turns and compares no step. And
inside a node a message is with its receiver when it is sent: a suspended process
takes in nothing, but what comes to it keeps the order in which it came, so suspending it cannot put a later
message ahead of an earlier one.

Now the script is that of `nodes:` with one node, and `GlaPlus.Replay.Local` finds the order:

- The script keeps the message of a `send`, a `GenServer.cast/2` or a `GenServer.reply/2` and sends it
  to the receiver at the step in which it arrives. A message does not say who sent it, and the BEAM promises an order
  for one sender and one receiver only. The agent on the node knows what it keeps for which pair: a message or
  a signal that would overtake an earlier message of its pair ends the script with `COULD NOT REPLAY`.
- An exit signal and a `DOWN` name their sender, and a returned reply and the request of a call are sent
  by OTP. They are not kept. The step that sends one is taken later: after all that its receiver looked at
  before it, and before the step in which it arrives. Steps of one process, steps
  on something shared, the end of a process and what can see it, and steps about time keep their
  order. The result is a run of the program with nothing held.
- If these cannot all hold there is no script, and the reason names the signal, the step that sent it and the step
  that the receiver had before it. `second_hand` is one: two processes monitor a third, one hears of its end and
  tells the other, whose own `DOWN` comes after that.
- A process that a signal ends has ended when the signal is sent. So what comes before its end in the trace comes
  before that step, also for those that are linked to it. A monitor of a process that has ended has its `DOWN` at
  once. `link/1` for one raises in a caller that does not trap exits, where the model has the request on its way:
  refused.
- A signal that cannot be kept and is still on its way when the trace ends is refused if it could be seen.
- `nodes:` together with `:all` is refused.

Every step is compared as with `nodes:`, so a wrong order would end with `COULD NOT REPLAY` and not with a verdict.

Random programs of three processes (sends, casts, replies, exits, monitors, links, receives with and without `after 0`)
found the rules that were missing: 17 of the first scripts ended with `COULD NOT REPLAY`, none with a false verdict.
With the rules above, 51 programs (six of them chosen from those): 33 scripts written, all of which came to the end of
the trace (17 `REPRODUCED`, a deadlock each; 16 `OUTCOME MATCHED`, for `:one_outcome`), 17 refused, 1 passed the check.

`Fix.LocalMessages` of step 200 has a script now; its test asserted the refusal. Tests:
`test/step221_async_replay_test.exs`.

## Step 222: what the review of step 221 found

### The verdict of a replay with delayed messages

In this program alice finds the row and then nothing in her mailbox, and the script said `REPRODUCED`:

```elixir
send(alice, :m)                    # bob
:ets.insert(table, {:sent, true})

[_] = :ets.lookup(table, :sent)    # alice
receive do :m -> :ok after 0 -> :nothing end
```

The program alone gave it in none of 2000 runs, `on_heap` and `off_heap`. A local send is in
the receiver's queue before `send` returns. The script had kept the message. That is a delay that the documentation
of signals allows, and no run that the BEAM has shown.

- A run in which the script kept a message ends with `REPRODUCED WITH DELAYED MESSAGES`, or `OUTCOME MATCHED WITH
  DELAYED MESSAGES`, status 0, and two lines before it say what that means. `mix gla.replay` takes both.
- The script keeps a message only if it has to. It kept every message of a `send`, a cast or a
  `GenServer.reply`, so nearly every trace would have had the new verdict, also that of two senders whose messages come
  in one order or the other. Now `GlaPlus.Replay.Local` first tries, for one message after the other, whether there is an
  order of the steps in which it goes straight to the mailbox, by the rules for a signal that cannot be kept.
  A plain `REPRODUCED` is a run in which the program sent everything itself.
- Not built: a mechanism by which the BEAM itself shows a kept order. One candidate is a receiver with
  `message_queue_data: :off_heap`, for the order of two senders: in the review's plain runs
  `moved` gave the other order in 2 of 2000. That does not help the program above, in which the receiver finds nothing at all.

### Other replays

- **An alias.** A message sent to a reference ended the script with `its receiver was not found`. The trace says
  whose the alias is. The script sends to the alias itself: if that has been taken away in
  between the BEAM drops the message, where the trace says that it is dropped.
- **`statems:`** were refused with "a gen_statem must be assigned to a node". The check came before the scenario had its one node. A cast that
  arrives late and one that does not are replayed. A state timeout is refused as a timer that fires, and the
  reason now names it.
- **A signal on its way when the trace ends** was refused if the property is an Elixir function. The script now
  asks the function twice, for the mailboxes without the signal and with it. If both answers are the same, the signal
  does not matter. If not, the run ends with `COULD NOT REPLAY` and the signal. An exit signal that would
  have ended its receiver is refused as before. For a message, two answers make a delay.
- **A monitor that arrives when both have ended.** alice monitors a helper, takes its word and returns; the helper ends, and the monitor
  arrives last. The rule put the helper's end before the monitor, for a `DOWN` with `:noproc`. There is no such message in the trace, for alice has
  ended. On a real node the `DOWN` is in her mailbox from the helper's end on. Only alice can see it,
  by looking: her looks come before that end, and nothing else is asked.
- `Agent.start` is refused as before.

### A law that compared nothing

`membership_consistent/4` passed, exhaustive, if `news` or `members` was always `nil`, `when:` never true, or the nodes apart at every end. Such a check is now
`NOT COVERED`, with a reason that begins with `vacuous:` and names which of these it was. For an entry of `finally:`
the ends count, for one of `invariants:` all states, and the reason is what came nearest to a comparison. In a random search it is one of the limits.
The kernel is as it was: an invariant in `MC.tla`, of a scenario with this law only, prints what was missing and is
not evaluated any more once something was compared. It adds no states.

Tests: `test/step222_replay_test.exs`, `test/step222_vacuous_law_test.exs`.
On step 221 24 of the 65 tests in the new and changed files fail. With ten runs of every script on OTP 28 all
verdicts are the expected ones: 130 `REPRODUCED`, 130 `REPRODUCED WITH DELAYED MESSAGES`, 7 of a matched outcome, and 60
`COULD NOT REPLAY`, from four scripts that the tests have spoilt and two whose property sees a signal on its way.
## Step 220: what is told between the two messages with which two scopes of `:pg` meet

A monitor of `:pg` on one node, a scope that starts on another, two joins there: "the first join that is
told names the first member" passed, exhaustive, on the three releases. It is wrong on all three.

### What OTP does

`pg.erl` (the same in 27.3.4.21 and 28.5.0.11) and `data_publisher.erl` (29.2.1). A scope that starts sends
`discover` to the scopes that are there. One that is asked answers with all its members (`sync`, on 29
`local_data`) and, if it does not know who asks, sends a `discover` back: two messages, one behind the
other. From the first on the new scope knows its peer and tells it of each join and leave. It answers with
its own members at the second. A join or leave between the two arrives first, by itself, and the answer
after it:

- OTP 27 and 28, `sync_groups/5`: a group of which the scope has members of that peer already is replaced,
  and nobody is told. **The member that was there before is never announced**, though `get_members` and later
  snapshots have it. `leave_remote/3` calls `maps:get(Group, Map)`: **a leave from a group of which it has
  nothing of that peer ends the scope** with `{badkey, Group}`.
- OTP 29: the answer is compared with what is there, and the monitor is told of the earlier member after the
  later one. A leave is told without a join before it, and if nobody is in the group,
  `ets:insert(Scope, {Group, Add, []})` with `Add = []` **makes a group with no members**, which stays in
  `which_groups/1` and in the snapshot of `monitor_scope/1` (a second such leave removes it).

Real nodes; 0 has joined, then what the first column says between the two messages:

| between | 27 and 28 | 29 | model before | model now |
|---|---|---|---|---|
| nothing | join 0 | join 0 | the same | the same |
| 1 joins | join 1; both are members | join 1, join 0 | join 0, join 1; or one message with both | has the nodes' |
| 1 and 2 join in one call | join 1,2 | join 1,2; join 0 | as above | has the nodes' |
| 1 joins another group | join 0 and join 1 | the same | the same | the same |
| 0 leaves | the scope ends, nothing told | leave 0, empty group | nothing; or join 0, leave 0 | has the nodes' |
| 0 leaves, the reader's node has a member too | leave 0, then the scope ends | leave 0 | as above | has the nodes' |
| 0 dies | the scope ends | leave 0, empty group | as above | has the nodes' |
| 0 leaves and joins | the scope ends | leave 0, join 0 | join 0; or join, leave, join | has the nodes' |
| 1 joins, 0 leaves | join 1, leave 0 | the same | not that one | has the nodes' |
| 1 joins and leaves | join 1, leave 1, join 0 | the same | not that one | has the nodes' |
| two groups, monitor of the scope, 1 joins `red` | join 1 in `red`, join 0 in `blue`; 0 in `red` never | the same, and join 0 in `red` | not those | has the nodes' |
| no monitor: 1 joins `red`, `get_members` | `[1]` | `[1]` | never 1 alone | has the nodes' |
| no monitor: 1 joins `blue`, `red` is read | `[]` | `[]` | always 0 | has the nodes' |

"Has the nodes'": the ends of the model contain it. The other ends are the runs in which the join comes at
another time. On three nodes each pair of scopes meets by itself (real nodes only: a third node that knew the
new scope was told of both joins while the first missed one; the model did not finish within 300 s).

There is no such time for the members of the older scope, which gets the question of the new one first, nor
where a link is made between two scopes that run: each is told of the link before anything that comes over it
(`net_kernel:monitor_nodes/1`), and its own question is the first message.

**It needs no hook.** A scope that starts on a second node whose processes join at once, with no process
suspended or traced: the join of the first member was never told in 192 of 1,000 rounds on OTP 27 and in 249 of
1,000 on 28, with all members in `get_members`. On 29 all were told, the later first in 999.

### The model

The two messages are no steps. The queue of updates that a scope has from another node says of each update what
is certain when it is made (the scope that sends it may not know this one; may not have been asked back; knows
it), and `PgTakes` gives what it can have been when it is taken: part of an answer, a change between the two
messages (`PgBetween`), the answer after those (`PgAfter`), or a change as such. In between the state has the
members that the answer will have (`pg_held`). `GlaOtp` selects what each release makes of it. On OTP 27 and 28
the scope can end (`pg_ends`), with its links and monitors.

An update is only taken as one between the messages while nothing says that the other scope has answered: what is
known by then is `met` and `pg_asks` of each pair of scopes. A new link gives no such update.

**Several members that leave in one update** were refused. The rule is clear. A call: one message with the list as
the caller gave it, also with processes that are no members. The end of a link, a node or a scope: one message for
each group, on 27 and 28 in the order that the group has here, on 29 in that of the other scope's own list (they
differ only after a meeting as above). The death of a process: one message for each group. The order of the
groups is that of a map's keys, and all are explored.

**More than OTP does.** The second answer of step 219 can still come at any time on 27 and 28 (one end more in
`scope_cut`/`two_groups`). **Less.** On OTP 29 `pg:leave/3` looks for the member in the caller's process and the
scope does not look again: two calls for one member at once both answer `ok`, the leave is told twice and the
empty group stays, on one node. In the model the check and the leave are one step.

The replay of a trace says at such a step that it cannot hold the scopes there.

### Cost

Generated / distinct states of step 219's program (no monitor; n members of one group):

| program | 27, 28 before | now | 29 before | now |
|---|---|---|---|---|
| the scope starts when all have joined, 1 | 624 / 204 | same | 624 / 204 | same |
| 2 | 2,029 / 564 | same | 1,436 / 404 | same |
| 3 | 9,985 / 2,404 | same | 3,260 / 804 | same |
| 4 | 76,515 / 16,324 | same | 7,308 / 1,604 | same |
| both run from the start, 1 | 7,918 / 1,760 | 15,545 / 3,352 | 7,918 / 1,760 | 15,545 / 3,352 |
| 2 | 55,983 / 10,440 | 89,597 / 16,344 | 23,147 / 4,616 | 42,035 / 8,216 |
| 3 | 335,057 / 52,904 | 560,349 / 87,960 | 63,292 / 11,464 | 109,109 / 19,480 |

The three programs in which both run from the start passed `:one_outcome` and are counterexamples now: they wait
for a member of one group and count those of another, and the first can be told between the messages. That is why
programs without a monitor and with one member in a group could not keep their counts: real nodes show it to
them (the last line of the table above).

In the comparison below, the programs with two scopes that run at once have 1.1 to 3.7 times the distinct states; the worst is a
program without a monitor on three nodes (`three_nodes_pg`, 146,464 and now 535,744): each of six pairs of scopes has two
facts more, what it knows and whether it may still be asked back. Taking the kind of the first update in a queue for
0 or 3 where that is all it says did not take away a state. Not done: a program whose groups cannot change any more
does not need them.

### OTP 29 beside the model

- Two nodes that meet again: a link that goes and comes back with joins on both sides, a scope that is killed and
  starts again: the nodes do what the model has (the link: one end on 29, two orders on 27 and 28).
- Random joins, leaves and deaths on three nodes, as such, with links cut and with scopes restarted, 80 rounds each,
  no hook: at rest members, groups and the news of the monitors agreed, and no join was told twice. A leave was told of
  a process whose join was not in 14, 2 and 8 rounds. In the rounds with restarts the
  monitors were made while the other nodes joined and left: each had every member once, in its snapshot or in a
  message.
- The empty group is against the documentation: "Groups are automatically created when any process joins, and are
  removed when all processes leave the group", and of `leave/3` "If the process is not a member of the group,
  `not_joined` is returned". On one node it is new in OTP 29.

**For upstream.** The join that is lost and the scope that ends are fixed in OTP 29: no report. The order in 29, later
before earlier, is within the documentation: the views of the nodes "may temporarily diverge", and "may receive updates
in a different order". The empty group has a draft.

### Tests

`test/step220_pg_meet_test.exs`. On real nodes bob's scope takes the genuine `discover` of alice's scope out of its
mailbox (`:sys.replace_state/2`), and gets it again when he has done what comes between: no message is made up and
none is lost, and no test waits for a time. Each case asserts the result of the nodes and all ends of the model.
With the kernel before this step 18 of the 24 fail, on each release.

Changed expectations:

| test | before | now | why |
|---|---|---|---|
| 167, a process that leaves two groups in one update | refused | two ends, the two orders of the groups | modelled |
| 219, `told_waits`/`joins_unknown`, 27 and 28 | the ends | the same ends and a `Deadlock` | alice waits for a join that is never told |
| 219, the same, 29 | 2 ends | also `[[0], [1]]` | later before earlier |
| 219, `told_nothing`/`joins_and_leaves` | 2 ends | also the end of her scope (27, 28), `:leave` (29); `allow_crash: true` | a leave between the messages |
| 81 `pg_cluster`, 83 `pg` | 4 ends; pass | `allow_crash: true`; on 27 and 28 also the end of the reader's scope (81) | the publisher joins and leaves while the scopes meet. Without the option the check stops with `NoCrash`, and OTP 27 and 28 do end there |
| 147, the replays with `:owner` | the shortest trace has no end of a scope | `allow_crash: true`; the control "the update before the first read" has an owner that does not leave (`stays/1`) | as above; and the shortest trace has the join and the leave in one update now, so that moving it changes nothing |
| 201, the VIEW alone and the note of one step | pass with fingerprint function 0 | pass with one of eight | below |

**A control that was a draw.** Step 201 shows that a wrong check, the VIEW without the note, passes a wrong program. Which of
two steps into one state TLC keeps depends on the order of the fingerprints, so on every field of the kernel's state. With
functions 0 to 11 of `-fp`, 8 of 12 passed on the kernel before this step and 10 of 12 do now, and function 0, the one the tests
use, is among the 2. The test asks for one of eight. (`417cfc9` was reverted for this very test.)

### Checks

`GLA_TIER=full scripts/compare_checks.sh` against `247cf98` (beta.4), OTP 28: 613 checks, 106 different; 45 of them without the
changed fields of the state (`pg_said` and `pgNet`). 36 of these are the generated programs, by the temporary path in their traces, with
equal counts. One has another verdict, `pg_mon_scope_cut`, which was refused. The rest have the same verdict:

| check | distinct before | now |
|---|---|---|
| `pg_mon_watch` | 420 | 676 |
| `pg_mon_watch_late` | 504 | 856 |
| `pg_mon_watch_cut` | 940 | 1,660 |
| `pg_mon_watch_stop` | 636 | 1,284 |
| `pg_mon_watch_two` | 596 | 1,076 |
| `pg_mon_scope_cut` | 565, refused | 13,460 |
| `node_restart_pg` | 776 | 888 |
| `three_nodes_pg` | 146,464 | 535,744 |
| `three_nodes_pg_line` | 41,216 | 114,560 |

No program without `:pg` has another count.

OTP 28: the full tier 3,440 passed, 0 failed; `PARTS=4 scripts/check.sh` 824 passed; `SLOW=0 scripts/upstream.sh` 259 passed; the file
of this step ten times, 24 passed each time. The seven test files that are new or changed, full tier: 144 passed on Elixir 1.19.7 with
OTP 27 and 144 on 1.21.0-rc.0 with OTP 29.

## Steps 220 to 222: validation

Merged onto `247cf98` (beta.4): step 221, step 222, step 220.

**Matrix on `a8756c3`:**

| Pair | Passed | Failed | Time |
|---|---|---|---|
| Elixir 1.19.7, OTP 27.3.4.21 | 3,493 | 0 | 1,263 s |
| Elixir 1.20.5, OTP 28.5.0.11 | 3,495 | 0 | 1,253 s |
| Elixir 1.21.0-rc.0, OTP 29.2.1 | 3,472 | 0 | 1,129 s |

On OTP 29 the stage that runs the tests tagged `:timing` one by one did not
start: mix asked to install Hex and found no SCM for `:ex_doc` (exit 1 after
0 s), so 23 tests did not run and the pair is marked failed. The five files
that hold those tests then ran on that pair: 71 passed, 0 failed. Why the
archive was not found is not known.

**The tests tagged `:upstream`** (OTP 28, by hand): 259 passed, 0 failed.

**Step 201's controls and `417cfc9`.** Step 220 found that the two controls
of a wrong check pass with some of TLC's fingerprint functions and not with
others, and that a change of the kernel's state is another draw; they ask
for one of eight now. `417cfc9` was reverted for the first of those controls
alone. It can come again.

**Open.** OTP 29: two `leave/3` of one member on one node both say `ok`
(a draft is there, the model does not have it); the meeting of three scopes
has no search that ends; a program of three nodes with `:pg` has up to 3.7
times the states.

## Step 223: readers of a `:pg` group that cannot tell the order of its members

Plan item A4. Since step 219 each order of the members that one node has in a group was a state of its own from
the moment an answer came (OTP 27 and 28), also in a program that only counts them: n! for n members.

### Two designs, and what was built

- **The order is chosen late** (D1). An answer leaves its members in a *tie*: one position in `seen`. A tie means "in
  the order of the pids, whatever that is". The order is chosen when somebody can tell it, and kept in `sys.pg_order`
  as before, so that it holds for all groups, readers and nodes.
- **Reads that cannot tell it** (D2). The compiler sees where the list of `get_members` goes. If the value is the same for every
  order, the read is another operation of the kernel (`pg_members_any`), which chooses nothing.

Neither is enough alone. With D1 alone a program that counts still has n! results of its read. With D2 alone nothing is
gained at all: the choice was made when the answer came, not at the read. So both are there, and one thing that follows from them:
in a program whose code has no other read and no monitor nobody can tell an order, `GlaPgOrdered` is FALSE, and the
kernel keeps no order in `seen` (`PgKeep`): no second answer, no difference between a join told as such and
one in an answer. On OTP 29 nobody chooses an order; there only the
last of these takes states away, and only in a group with members of two nodes.

What chooses an order, in all other programs:

- a process that gets the list: `get_members` outside the list below, the snapshot of `monitor/2` and `monitor_scope/1`. One
  successor for each order of the ties in the list;
- an answer with members of a group that is **watched**. The message to the watcher is a list, and its receiver can match on
  it; when the link ends the members leave in the order they have here. So with monitors nothing is saved for the watched
  groups. The analysis of the reads does not apply there: what a receive does with the list is not at one place in the code;
- an answer that replaces a list only if it has another order (the second answer of step 219, the answer of step 220), where that
  moves the members in front of those of another node (`PgUnsure`). Where nobody is in front of them the result is a tie, which
  has the case "the same order" in it.

### What the compiler recognises

`pg_readers/1`, on the Core Erlang of every module that is not a library: a call of `:pg.get_members/1,2` whose value is an argument of one of these, directly or through a
variable that is there **once** and not inside a function:

- `length/1`, `Enum.count/1`, `Enum.empty?/1`;
- `Enum.member?/2`, `:lists.member/2`, and `x in list` (since Elixir 1.20 it is compiled to `Enum.__in__/2`);
- `Enum.sort/1`, `:lists.sort/1`, `:lists.usort/1`, `MapSet.new/1`;
- `==`, `===`, `!=`, `!==` with a list of at most one element that is written out (`== []`, `== [pid]`);
- a `case` whose clauses are `[]` or a variable that is not used.

Everything else is the read that explores all orders: a variable used twice, a function that has the list in it, `hd`, `[h | t]`,
`List.first`, `Enum.at`, `Enum.map`, `for`, `==` with a longer list, a list that is returned, sent, or given to another
function, a call by `apply/3` with a computed name. Also `length(Enum.reverse(list))`, and `Enum.any?` with a function: nobody looks into
those. A scenario with stubs does not use this rewrite. A stub may see
the list inside one of the functions above, for instance `Enum.to_list/1` inside `MapSet.new/1`.

`Enum.sort/1` is what it was: the model sorts pids by their rank in the scenario, whatever `sys.pg_order` says (step 219).

### Why it is sound

- A read by `pg_members_any` gives one permutation of the list. Its value goes into one call, and that has the same value, and the
  same error, for every permutation: so every state after the call is one that the other read has too, and for each order the
  other read chooses there is this one. Between the read and the call the list is in the frame of the process only, which no
  other process can see.
- A tie stands for all linear extensions of `sys.pg_order` on its members. The joins, leaves and merges of `seen` only compare
  positions of different entries; they put a tie as a whole before or behind others, as they did with each of its orders. Each place that looks inside
  a tie is in the list above, and chooses from `PgOrders`, the set that the answer chose from before.
- A tie is written in one way: once `sys.pg_order` has the order of all its members it is replaced by that, in all
  scopes at once (`PgSettle`). That does not mean that there are never more states than with the order chosen first: a
  state with a tie is there beside those in which its order is known. Most programs have fewer, but `own_in_front` (see the review below) has
  3,652 distinct states for 3,300 with `GLA_PG_ORDER=eager`. The ends are equal.

### Replay

A trace has members whose order it does not know. The script compares who is there (`ties` of a step in which the scope takes an update,
`any_order` of a read), and the order of the others as before. So a trace of such a program no longer ends with `COULD NOT REPLAY` because
the model had taken another order than the nodes have. A read that tells the order is compared with it.

### Controls

`GLA_PG_ORDER=eager` in the environment gives the kernel of step 220 back (`GlaPgEager`): same counts as on `main` in the programs
of the cost table below, `:any`, with 2 to 4 members (late) and 2 and 3 (from the start).

`test/step223_pg_readers_test.exs`, `test/fixtures/pg_readers.ex`: each shape of the list, three that cannot tell the order and are not
recognised, and seven that can tell it, in a program that reads before and after an answer. Each is checked with and without the option, and the ends are equal
on OTP 27, 28 and 29. Three more have a member of the reader's own in the group, so that the second answer moves
the others, and one of them reads one group by length and another one in order.

Distinct states with the order chosen late / with the option, and the number of ends (the same set in every row but the last):

| reader | OTP 27, 28 | ends | OTP 29 | ends |
|---|---|---|---|---|
| `length`, `Enum.count`, `Enum.empty?`, `== []`, `[] ===`, `!= []`, `in`, `:lists.member`, `Enum.sort`, `:lists.sort`, `:lists.usort`, `MapSet.new`, `case` with `[]` and `_`, `in` with a variable (14 programs, each) | 1,220 / 2,036 | 2 | 1,220 / 1,220 | 2 |
| `== [pid]` | 900 / 1,396 | 1 | 900 / 900 | 1 |
| not recognised: a variable used twice, in a function, `length(Enum.reverse(...))` (each) | 1,732 / 2,036 | 2 | 1,220 / 1,220 | 2 |
| `hd` (`[pid \| _]`), `List.first`, `Enum.at`, the whole list, `[h \| t]` in a `case` (each) | 1,732 / 2,036 | 4 | 1,220 / 1,220 | 2 |
| `==` with a list of two | 1,572 / 1,716 | 3 | 1,220 / 1,220 | 2 |
| sent in a message | 2,628 / 2,996 | 4 | 1,732 / 1,732 | 2 |
| `for` that sends to each | 3,396 / 3,764 | 4 | 2,116 / 2,116 | 2 |
| a member of the reader's own, the whole list | 20,664 / 25,144 | 5 | 11,640 / 11,640 | 3 |
| the same, `length` and `in` | 13,304 / 29,240 | 2 | 12,408 / 13,432 | 2 |
| the same, `length` of one group and the whole list of another | 36,296 / 44,232 | 5 | 18,888 / 18,888 | 3 |
| the wrong classification of `hd` | 1,220 / 2,036 | 2 of 4 | 1,220 / 1,220 | 2 |

Generated programs, by hand on OTP 28: one to three joins and leaves of up to three processes in one or two groups, a reader with reads in order or by length, with and
without a member of its own, a monitor, and a link that is cut at the end. Of 60 programs 54 finished within
300 s with the option and without it, 15 of them with a monitor: the ends are the same in all 54, 42 have fewer states and none has more. The
other 6 all run both scopes from the start: two finish only without the option, four do not finish in either.

**Real nodes**, each release, with bob's scope suspended until alice has read once: `length` `{0, 2}`, `in` `{false, true}`, `Enum.sort`
`{[], [0, 1]}`, the `case` `{:nobody, :somebody}`, `hd` `{:nobody, 1}` on OTP 27 and 28 and `{:nobody, 0}` on 29. Each is an end of the model, whose ends are in the test as a list.

**The wrong classification.** `wrong_first` is the reader with `hd` and the read that chooses no order. It has 2 of the 4 ends, and with the option all 4.

### Cost

Step 219's program (alice reads once; bob has n in one join), OTP 28, distinct states and seconds for the whole check, `main` of step 222 and now:

| members | `length`, `:any`: before | now | `length`, `:by_start`: before | now | `hd`, `:any`: before | now |
|---|---|---|---|---|---|---|
| scopes met late, 2 | 564 (1.6 s) | 404 (1.4 s) | 404 (1.4 s) | 404 | 564 (1.6 s) | 468 (1.4 s) |
| 3 | 2,404 (2.4 s) | 804 (1.4 s) | 804 (1.5 s) | 804 | 2,404 (2.3 s) | 1,444 (1.8 s) |
| 4 | 16,324 (9.4 s) | 1,604 (1.9 s) | 1,604 (1.9 s) | 1,604 | 16,324 (8.9 s) | 7,492 (4.6 s) |
| 5 | 155,524 (182 s) | 3,204 (2.5 s) | 3,204 (2.6 s) | 3,204 | 155,524 (183 s) | 64,132 (38 s) |
| both from the start, 2 | 16,344 (7.1 s) | 8,984 (4.2 s) | 12,056 (5.4 s) | 8,984 | 17,560 (7.3 s) | 14,552 (6.3 s) |
| 3 | 87,960 (38 s) | 21,400 (8.9 s) | 28,888 (12 s) | 21,400 | 96,984 (42 s) | 50,424 (20 s) |
| 4 | no verdict in 300 s | 49,688 (21 s) | 67,352 (31 s) | 49,688 | no verdict in 300 s | 284,824 (137 s) |
| 5 | no verdict in 300 s | 113,176 (51 s) | 153,880 (79 s) | 113,176 (52 s) | not run | not run |

A program that counts has the same states with `:any` as with `:by_start` now, from the start fewer than `:by_start` had before. `hd` with `:by_start` has the
states that it had (1,604 late and 72,600 from the start with four members).

What is left is the n! of a program that looks at the order, from the read on.
Not done: `hd` needs the first only, n choices and not n!.

### Checks

- OTP 28.5.0.11, every test file that mentions `:pg`, full tier: 621 passed, 0 failed. Fast tier of all files: 869 passed, 0 failed. Upstream
  checks without the slow ones: 259 passed, 0 failed.
- OTP 27.3.4.21 and 29.2.1, the tests of this step and of steps 147, 167, 219 and 220, with the names in the kernel: 133 passed, 0 failed on each.
- The tests of this step that start real nodes, 10 times on OTP 28: 10 times 6 passed.
- All checks of the full tier against `main` of step 222: 613 on both sides, the same verdicts, reasons and ends. 45 differ. In 43 only the
  trace does, by line numbers in the kernel (in one of them also by the name `pg_members_any`). Two have fewer states, both with `:pg`:
  `three_nodes_pg` 314,688 for 535,744 and `three_nodes_pg_line` 91,584 for 114,560.

### The review, and two more tests

A review of this step compared 21 programs of its own with and without `GLA_PG_ORDER=eager`: no lost end. It also took single choices out of
the kernel, and ran the tests of steps 219 and 223 (64) and programs of its own on that (OTP 28):

| taken out of the kernel | the 64 tests | a program, ends for the right ones |
|---|---|---|
| a read chooses no order (`PgReadOrders`) | 26 fail | 1 for 6 |
| the order that a read chose is not kept (`PgRead`) | not run | 24 for 6 |
| `PgUnsure` is FALSE | **none fails** | 6 for 4, two of them impossible |
| news of a watched group chooses no order (`PgNews`) | 3 fail, all of step 219 | 3 for 4 |

So the last two have a test in `test/step223_pg_readers_test.exs` now, with the ends as a list, and the ends of the kernel without the choice as the control. `own_in_front`:
bob's two join one by one, alice's own member comes in front of them, and a second answer may come. It has 4 ends. Without `PgUnsure` there are also
`{[0, 2, 1], [2, 1, 0]}` and `{[2, 1, 0], [2, 1, 0]}`: bob's members moved to the front by an answer that has them in the order they were in. `watches`: a monitor that is made in another module, the
`length` of another group, and a link that is cut. It has 4 ends, and without the choice `{true, [1, 0], 2, [1, 0]}` is lost: told of the join, in
the other order. On OTP 29 nobody chooses an order: 1 end and 2 ends, the same without the choices. Neither was run on real nodes.

## Step 223: validation

**Matrix on `4877777`** (the two tests of `9d6059e` came after; their file
ran on the three pairs, 35 passed each):

| Pair | Passed | Failed | Time |
|---|---|---|---|
| Elixir 1.19.7, OTP 27.3.4.21 | 3,526 | 0 | 1,438 s |
| Elixir 1.20.5, OTP 28.5.0.11 | 3,528 | 0 | 1,463 s |
| Elixir 1.21.0-rc.0, OTP 29.2.1 | 3,528 | 0 | 1,372 s |

The stage of the tests tagged `:timing` ran on all three this time.
**The tests tagged `:upstream`** (OTP 28, by hand, on `4877777`): 259
passed, 0 failed. Track A of the plan is done with this step.

## Track B: review fixes

### A client named `cs`

Since 68 names were freed, a process could be called `cs`. The text of `checks: [:permanent_children_alive]` had a
`LET cs` for the children of a `DynamicSupervisor`, so TLC stopped with `Multiply-defined symbol 'cs'`. It is `gla_cs` now.

The reserved names are read from `priv/tla`, and the text in `lib/` was not looked at. Freeing a name there could open such a hole without a sign
of it. Two tests in `test/process_names_test.exs` close it:

- Every string in `lib/` that looks like TLA+ is scanned, without running anything, for names that a process can have. `cs` was the
  only one. The other plain words there (`old`, `new`, `size`, `extra`, `up`, `id`, `keys`, ...) are reserved, so a process with such a
  name is refused. If one is freed in `priv/tla`, the test names the line in `lib/` that still has it.
- The modules are generated, without TLC, for every check by name and for every law in `Laws`, and scanned. This sees the names that the
  compiler puts together. A new law has to be added to the list, or the test fails.

### Two laws that had nothing to check

`bounded_concurrency/2` passed if `active` was `[]` in every state, and `waiters_released/2` if nobody was ever listed as a waiter. Both are now `NOT COVERED`
with a reason that begins with `vacuous:`, in the way of step 222: one function for each law says whether a state had something to
check, and it is not asked again once it had. The kernel is as it was, and there are no more states. In a random search the reason is one of the limits.

- A limit of 0 is left out. It asks that nothing is ever active, so an empty list is what it is about.
- A limit that was never reached is not reported. That is what `cover:` is for.
- `bounded_concurrency` in `finally:` and `cover_finally:` is refused with an `ArgumentError` when the scenario is made. At the end of a run the
  operations are over, and the law would hold for any program that gives everything back.
- The control of `waiters_released` on the BEAM asks the law about the reader's mailbox. Before, it only looked for the message.

Tests: `test/vacuous_capacity_test.exs`, `test/process_names_test.exs`, `test/capacity_laws_test.exs`.

## Track B: validation

The fifteen commits of track B, taken onto step 223 (`528c7c4`), then the
two of the review fixes.

**Matrix on `528c7c4`:**

| Pair | Passed | Failed | Time |
|---|---|---|---|
| Elixir 1.19.7, OTP 27.3.4.21 | 3,545 | 0 | 1,598 s |
| Elixir 1.20.5, OTP 28.5.0.11 | 3,547 | 0 | 1,737 s |
| Elixir 1.21.0-rc.0, OTP 29.2.1 | 3,547 | 0 | 1,448 s |

(a review and a second agent ran beside it; the times say little.)

**The comparison with step 223, full tier:** 613 checks, 44 different, in
the recorded states (44) and the trace (36) only: names that were freed,
and process slots that are gone. No verdict, reason, count or end differs.

**The tests tagged `:upstream`** (OTP 28, by hand): 259 passed, 0 failed.

The review fixes change `lib/` and tests: their files ran on the three
pairs, the fast check and the default comparison (0 different).

## Step 224: what a library module exports, and what an operator hides

A review of track B found three wrong results that were called exhaustive. All three held. Each comes from something the compiler
took for granted about a library module.

### Calls of functions that are not exported

Step 215 made a call of a private function the error `undef`, for the scenario's own modules. Of a library module the function ran.
Now a remote call of whatever a module does not export is that error: written out, `apply/2,3`, `:erlang.apply`, `&Mod.fun/n`, `Function.capture/3`, `spawn/3`, and with the
function or the list of arguments a value of the run.

- The exports are read from the module's BEAM file (`Loader.exports/2`), from `ebin:` if it has one. For `Registry`, `:pg` and
  `:global` this is the real module, not the model's. `function_exported?/3` asks the same.
- Only a call that is a remote one in the source is looked at. A library function that calls a private function of its module does so by
  a local call. Where the model has a version of its own for such a function (`Regex.do_run/3`), the compiler marks the call it writes.
- The error has one frame, `{Mod, :fun, args, []}`. `rescue` takes the fields of the `UndefinedFunctionError` from it, as on the BEAM.
  They were nil, for the scenario's modules too.
- With the function computed and the module written out, everything that is not among the exports is the error. With the module itself a value, a library module
  stops the check, as an exported function of it does.
- A function that a module of the scenario does not have at all still stops the check, as in step 215.
- Of a module that cannot be read nothing is known: the check stops.

`test/step224_not_exported_test.exs` has 27 functions that are there and private on all three pairs, and 6 that are nowhere, each in
five forms. The BEAM gives `{:undef, Mod, :fun, n}` for all 165, and so does the model. Before, by function (OTP 28):

| | written out | with the name computed |
|---|---|---|
| exhaustive pass with what the private function returns | 18 of 27 | 0 |
| the private function ran and failed in another way | 5 | 0 |
| unsupported | 4, and the 6 that are nowhere | 33 |
| now | `undef`, as the BEAM | `undef`, as the BEAM |

| function of the module itself | now |
|---|---|
| `Mod.module_info/0,1` | unsupported, as before |
| `Mod.__info__/1` | runs for an Elixir module, `undef` for an Erlang one |
| `Mod.behaviour_info/1` | unsupported for a behaviour, `undef` for any other module |

### Stubs that an operator hid

`Enum.sort/1` is an operator of the model and calls nothing. With a stub of `:lists.sort/1` the check went on without the stub and did not say so.

The choice was between translating the library's code and refusing. Translating was chosen wherever there is code to translate,
since what cannot be translated refuses by itself:

- `GlaPlus.LibraryCalls` reads which functions a library function reaches in the installed code. `hidden/1` in the compiler
  asks it for stubbed functions, for each function that the compiler answers itself: the operators, the functions of `GlaPlus.Prelude`, `Process`, the
  loops and the lists made of maps.
- If there is one, the operator is not used (`from_source?/1`). The library's code is compiled, and the same question is asked for the calls in it.
- Not looked into: logging, `inspect/1` in the text of an error, and a BIF. `module.fun()` with the module a value is followed for `Enumerable`, `String.Chars` and `List.Chars`.
- `GenServer`, `:gen_statem`, `:erpc`, `:ets`, `Task.async_stream` and the other parts that are the kernel's have no code to put in their place. Refusing them
  would stop most scenarios with a stub of `:erlang.monotonic_time/0`. The assumptions name the stub and the function in which it is not used.
- Every stub that was used nowhere is named in the assumptions too.
- The text of a result (`Check.format/1`) has one line for each stub that either of the two names.

Three more places did not ask for a stub at all, and do now: a callback or the first function of a client, a call whose module or function is a value, and a loop
with an effect in its function (`Enum.each/2` itself stubbed).

A scenario without stubs, and without a library module of its own, does not ask any of this.

### Library modules in `ebin:`

Step 223's rewrite of the readers of `:pg` was off with any stub and on with a `MapSet` of the scenario's own. It is `hidden/1` that decides now: the rewrite is off for
a consumer that is, or reaches, a module which is not the installed one. The same holds for every operator. "Not the installed one" is by the MD5 of the code, so a
directory with the same modules changes nothing. A BIF stays what it is.

For a part of the model there is no code to run: another `GenServer`, `:gen_server`, ... stops the check at the call, and another `Registry` (without `registry: :source`), `:pg` or
`:global` before the translation.

## Track B follow-ups and step 224: validation

The seven commits after track B (two wrong passes of step 223, the report
at a stack limit, four more names, weights), then step 224 and the text of
the stubs a check did not use.

**Matrix on `81fe4ee`** (nothing else ran beside it):

| Pair | Passed | Failed | Time |
|---|---|---|---|
| Elixir 1.19.7, OTP 27.3.4.21 | 3,597 | 0 | 1,173 s |
| Elixir 1.20.5, OTP 28.5.0.11 | 3,599 | 0 | 1,228 s |
| Elixir 1.21.0-rc.0, OTP 29.2.1 | 3,599 | 0 | 1,189 s |

**The tests tagged `:upstream`** (OTP 28, by hand): 259 passed, 0 failed.

**The comparisons, full tier.** The seven commits against track B: 613
checks, 37 different, in the recorded states and the trace only. Step 224
against those: 0 of 613 different once the name of a temporary directory
in generated programs is taken out.

**Load.** The matrix of the seven commits alone, run beside an agent's
searches, had one failure on OTP 27 (step 215, the probe that waits 40 s
for a race on the BEAM) and two in the tests tagged `:upstream` (step 101,
real nodes, "none followed the scenario's timeline"). Alone, the step 215
file passed on OTP 27 and the step 101 file three times. Real-node tests
say nothing when something else runs.
