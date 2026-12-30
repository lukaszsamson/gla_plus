# Elixir's `DynamicSupervisor`, checked from its own source

A campaign run by choice. It is no part of the test suite, of
`scripts/check.sh` or of the matrix. The code under check is the installed
Elixir's `DynamicSupervisor`, unmodified, as the callback module of a
GenServer. GLA+ has no written model of it (`lib/gla_plus/models/` has none),
so there is no comparison of source and model as in `campaigns/task_stream/`.
Everything that is not `DynamicSupervisor` itself (`GenServer`, `:gen`,
`:proc_lib`, timers, links, monitors) is GLA+'s model of it.

## Running it

    sh campaigns/dynamic_supervisor/run.sh 28                 # Elixir 1.20.5 / OTP 28, with the mutants
    sh campaigns/dynamic_supervisor/run.sh 29                 # 1.21.0-rc.0 / OTP 29
    sh campaigns/dynamic_supervisor/run.sh 27                 # 1.19.7 / OTP 27
    MUTANTS=only sh campaigns/dynamic_supervisor/run.sh 28
    sh campaigns/dynamic_supervisor/one.sh 28 260 max_two async           # one scenario
    elixir campaigns/dynamic_supervisor/beam/noproc_hang.exs 20
    elixir campaigns/dynamic_supervisor/beam/stop_killed.exs              # no dependencies

`one.sh` does not compile: it uses the build that `run.sh` makes, so run
`run.sh` for that release once first.

One check at a time, one line for each: number and name, mode, verdict,
distinct states, seconds, number of different ends. The report with the trace
is in `_gla/dynamic_supervisor/OTP/NAME.MODE.txt`. "sync" is
`async_signals: false`, "async" is `async_signals: true`: only there can the
supervisor hear of a child's end later than somebody else.

- `client.ex`: the children and callers (`DS.C`, `DS.W`), the laws (`DS.P`), a stub (`DS.Stub`)
- `scenarios.exs`: the scenarios, each with the number of "What was checked"
- `mutants.exs`, `mutants.txt`: broken copies, and which scenario has to catch each
- `beam/`: standalone scripts
- `gaps/`: the smallest scenario of a GLA+ gap

One stub: `report_error/5` in `term_report` only (the log becomes a message).
Most children are plain
linked processes and no GenServers, which costs fewer states; `bad_starts` and
`start_vs_stop_server` have GenServers.

## What was checked

1. `start_child/2` against the end of the supervisor: `DynamicSupervisor.stop/3` (`start_vs_stop`, `start_vs_stop_server`), the parent's end with `:normal` and with a crash (`start_vs_parent_*`), a kill (`start_vs_kill`). The caller has a pid or an exit with the supervisor's reason or `:noproc`, in every run; no child is left. Also a stop with a child that has to be killed (`stop_two`), a stop during which the supervisor is killed (`stop_killed`), and a stop with a child that unlinks (`stop_noproc`).
2. `max_children: 1`: never two alive, in every state (`max_two`, `max_racing`, `max_vs_restart`, `max_after_*`); who is refused, and when (below).
3. Restarts: each of the three types against `:normal`, `:shutdown`, `{:shutdown, _}` and `:boom` (`restarts_*`); one crash too many ends the supervisor and the other child (`intensity`); starts while it gives up (`start_vs_give_up`); crashes that are far enough apart (`intensity_apart`), or 1.5 s with `max_seconds: 1` (`intensity_rounded`).
4. `terminate_child/2` against the child's crash and restart (`term_vs_crash`), its normal end (`term_vs_normal`), a second `terminate_child/2` (`term_twice`), a restart that fails and is tried again (`term_restarting`), a child that takes its link away (`term_unlinked`), and what is logged (`term_report`).
5. `init/1` that returns `:ignore` or `{:stop, _}`, exits or raises (`bad_starts`); children that ignore `:shutdown` (`term_stubborn`), that are killed at once (`term_brutal`), or need exactly as long as they are given (`term_slow`, `term_slow_two`, `term_slow_two_race`).
6. `which_children/1` and `count_children/1` beside two starts (`look_starts`), after a child's end (`look_after_end`, `look_after_noproc`), and during a restart that fails (`look_restarting`).

### What "at that moment" means for `{:error, :max_children}`

The limit is compared with the supervisor's table when it handles the request,
not when the caller asks and not with the processes alive. The table has

- the children that live;
- a child that has ended while its `:EXIT` waits in the mailbox behind the request, or is not there yet;
- a child that waits for its restart after a restart that failed (`max_restarting`): refused with no child alive at all, for as long as the restarts go on.

A permanent child that crashes keeps its place in between: another caller never
gets it (`max_vs_restart`). In the other direction the limit holds strictly:
never more alive than allowed.

In `max_racing` the first caller starts a temporary child that exits
immediately. The second starts an idle child. Coverage requires all three
outcomes: both succeed in turn, the first is refused, and the second is
refused. Two refusals would violate the final property. In `look_starts`
the two children start in sequence and stay alive. The returned pids must
be those of a prefix of that sequence, with no duplicates, in either order.

## Findings: Elixir's behaviour, confirmed on the BEAM

The counts are from one macOS arm64 machine under heavy other load. Read them
as "it happens", not as rates.

### 1.21.0-rc.0: a stop can hang for ever

`stop_noproc`, sync and async, is a deadlock on 1.21.0-rc.0 and passes on 1.19.7 and
1.20.5. `unlink_flush/3` takes a `:DOWN` with the reason `:noproc` to mean that
the child ended before it was monitored. It then looks at the supervisor's
links, once for all children, and waits without a limit for the `:EXIT` of a
child that was linked at that look. The comment there says that such a child
can no longer unlink itself. That is not so for a child that ends *with* the
reason `:noproc` after it was monitored:

1. child a is dead when it is monitored; its `:noproc` makes the supervisor look at its links, and b is among them;
2. b, asked to stop, calls `Process.unlink(supervisor)` and then `exit(:noproc)`;
3. b's `:DOWN` says `:noproc`, b was linked at the look, and its `:EXIT` never comes.

The timer does not help: it has a message for `wait_children/5`, and the
supervisor waits in `unlink_flush/3`.

Original run of `beam/noproc_hang.exs`, 200 supervisors for each row, two seconds for each stop:

- 1.21.0-rc.0: 200 of 200 hang (in `unlink_flush`, b dead); 0 of 200 in each control: a alive, b not unlinking, b ending with `:shutdown`
- 1.20.5: 0 of 200 in all four rows; 1.19.7: 0 of 100 in all four

The current script holds the third start until it sees the stop request in
the mailbox and, in the rows that kill a, has received a's DOWN. Child b
waits for the supervisor to block in `wait_children` before it unlinks.
These checks replace sleeps that could miss the race under load.
The script sets `shutdown: 100` and checks whether the timer message is
in the mailbox after two seconds. An extra row replaces
`exit(:noproc)` with `:proc_lib.stop(a)` after a has died. That call exits
with the same bare reason. A wrapped exit such as the one from
`GenServer.call/3` would take another path.

It takes a child that unlinks from its supervisor and ends with the bare atom
`:noproc`, which is rare. The copy `fixed_links` looks at the links again for each such child and
passes. That is what the code did between 965944773 and 7fdb44f08 ("Snapshot
links once ..."), and what OTP's `supervisor` does (both read, not run). The
checkout of v1.21 that was read (deaff30e5) has the same code as the rc.

### 1.19 and 1.20: a supervisor killed while it stops leaves a child behind

`stop_killed`, sync and async, fails on 1.19 and 1.20 and passes on 1.21.
`monitor_child/1` takes the link away, and `exit_child/3` sends `:shutdown`
after that. A kill in between leaves a child that has no link and was asked
nothing. It lives on, though it does not trap exits.

`beam/stop_killed.exs`, supervisors with 100 children, alive 100 ms after the
supervisor's end; "killed" is `Process.exit(sup, :kill)` at a random moment of
the stop, "parent" a `Supervisor` that stops it with `shutdown: 0`:

- 1.19.7: killed, 176 of 400 supervisors left a child; parent, 8 of 400
- 1.20.5: killed, 1,009 of 1,500; parent, 67 of 1,500
- 1.21.0-rc.0: killed, 0 of 1,500; parent, 0 of 1,500

Never more than one child for each supervisor, as the code says. The default
child spec of a `DynamicSupervisor` has `shutdown: :infinity`, and OTP's
documentation of `supervisor` warns of this race for any other value. 1.21
keeps the link until the child has ended; the copy `fixed_link` does that to
1.20's source, and passes.

### A child that is known to be gone still counts

`max_after_noproc` and `look_after_noproc`, async, all versions. A caller knows
that a child has ended (its name is free, or a monitor or a call says
`:noproc`), and the supervisor does not know yet. `start_child/2` is refused
with `:max_children` and no child is alive; `which_children/1` lists the dead
pid, and `count_children/1` counts it as active.

`beam/known_dead.exs`, rounds with the wrong-looking answer, for a plain
process, a GenServer, and a process with an ETS table:

- the name is free (`Process.whereis/1`), 1.19.7: refused 685, 673 of 50,000 and 33 of 1,000; listed 1,248, 1,238 and 55; counted 1,219, 1,313 and 42
- the same, 1.21.0-rc.0: refused 682, 591 and 26; listed 947, 810 and 50; counted 1,038, 1,078 and 73
- the same, 1.20.5, of 20,000 and 400: refused 259, 320 and 11; listed 565, 523 and 32; counted 363, 406 and 22
- a monitor asked for after that says `:noproc`, 1.19.7: refused 100, 94 and 4; listed 139, 142 and 6; counted 126, 124 and 9
- the same, 1.21.0-rc.0: refused 114, 118 and 10; listed 132, 142 and 3; counted 136, 114 and 16
- the same, 1.20.5, of 20,000 and 400: refused 64, 4 and 1; listed 4, 8 and 0; counted 0, 0 and 0

1.19.7 and 1.21.0-rc.0 are one run each. On 1.20.5 the script ran eight times;
the row above is one of the two runs that had it in most questions. The others
had it only in the first rows (refused, at most 378 of 50,000), or not at all.

The effect depends on where the scheduler puts the processes. No
documentation promises otherwise; a caller that starts a replacement has to
expect the refusal. For a caller that monitored the child in time see "Counterexamples
of the model that the BEAM did not show".

### `max_seconds` can be almost a second longer

`intensity_rounded`: `max_restarts: 1, max_seconds: 1` and two crashes 1.5 s
apart end the supervisor. The time is taken in whole seconds and compared
with `<=`. `beam/window_rounded.exs`, 100 supervisors for each row, how many gave up:

- crashes 900 ms apart: 100, 100, 100 (1.19.7, 1.20.5, 1.21.0-rc.0)
- 1200 ms: 82, 82, 82; 1500 ms: 50, 50, 45; 1800 ms: 24, 20, 19
- 2100 ms: 0, 0, 0

OTP's own `supervisor` does the same (78, 53 and 22 on OTP 28), so this is
shared behaviour, not a slip of `DynamicSupervisor`. The model starts its clock
at 0 and so has only one of the two outcomes.

### Known upstream, and fixed: the reason that is lost, the timer that is left

Both are #16020 of Elixir, found again by the scenarios.

- `term_report`, async, 1.19 and 1.20: a child ends by itself with `:boom` just before `terminate_child/2` monitors it, and the supervisor reports `:noproc`. `beam/reason_lost.exs`, 300,000 children for each pair, reports with `:noproc` / with `:boom`: 1.19.7 1,032 / 917; 1.20.5 167 / 421; 1.21.0-rc.0 0 / 697. By default Elixir's logger does not show these reports (`handle_sasl_reports: false`); the script removes that filter.
- `term_slow` and `term_slow_two`, async, 1.19 (a timer is left at the end): the shutdown timer has fired and its message is on its way when it is cancelled. `beam/stray_timer.exs` saw the message arrive later, logged as unexpected: 1 in 8,000 and 1 in 24,000 rounds of two children on 1.19.7, 0 in 8,000 on 1.20.5. What the model shows beyond that is below.

## Counterexamples of the model that the BEAM did not show

(The first of them it does show if the supervisor has an `off_heap` mailbox and
many senders: `campaigns/local_order/beam/known_dead.exs`.)

- **The caller has the `:DOWN` of a child it monitored in time**, and the supervisor does not have the `:EXIT` (`max_after_down`, `look_after_end`, `look_restarting`, async, all versions). `beam/known_dead.exs`, rows "down": 0 of 303,000 on each pair. Also tried: children with 2,000 links and 2,000 other monitors, and callers and supervisors with `message_queue_data: :off_heap` beside 60 busy callers: none (1.20.5 and 1.21.0-rc.0, 40,000 a row; those scripts are not kept). The reason, read in `erl_process.c` of an OTP 30 checkout: a process that ends signals its links first and its monitors after that. It is a fact of the implementation; the documentation orders only the signals between two processes.
- **1.19: the late timer crashes the supervisor** (`term_slow_two_race`, async; the copy `timer_1_19` does it to 1.20's source). If the message arrives while the next `terminate_child/2` waits, `Map.fetch!/2` raises for a timer it does not know, and the supervisor and all its children end. In the rounds of `beam/stray_timer.exs` above the message came twice and the crash never.

## What held

No counterexample to these on any version, apart from the findings above:

- a caller of `start_child/2` always has an answer or an exit, whatever ends the supervisor;
- no child is left by a stop, by the parent's end or by giving up, also not one that ignores `:shutdown`;
- never more children alive than `max_children`;
- the table of the three restart types; one crash more than `max_restarts` ends the supervisor and the other children;
- after `terminate_child/2` returned `:ok` the child is dead and does not come back, also if its restart was being tried. `{:error, :not_found}` in `term_vs_crash` means that the child crashed before and was replaced: the new one lives on, with another pid;
- of two callers that terminate one child one has `:ok`;
- a child that fails to start leaves nothing in the table;
- a child that needs exactly its shutdown time leaves no timer and no message (1.20 and 1.21);
- beside two starts, `which_children/1` and `count_children/1` agree with some moment of the supervisor. During a failing restart they say `:restarting`, 1 spec, 0 active.

## GLA+ gaps

- `gaps/flush.exs` isolated a difference in `demonitor(ref, [:flush, :info])`:
  with an active monitor the BEAM leaves pending progress messages
  alone, and with a spent monitor it removes the first matching five-tuple
  by reference, where the model removed every five-tuple with that tag and
  reference. Since step 194 the scenario passes.

- `:maps.from_keys/2`, which 1.21's `DynamicSupervisor` calls whenever a child ended before it was monitored, was unsupported and stubbed here. It is in the model since step 193: `gaps/from_keys.exs` passes, and `stop_noproc`, `term_report` and `term_unlinked` have the verdicts and numbers of states that they had with the stub, sync and async.
- **An order of signals that the BEAM's implementation has is not in the model** (links before monitors, above). This is as the guide's text on `async_signals` says, and more general than the BEAM of today; a report does not say that a counterexample depends on it. `max_after_down` is the smallest case here.
- `campaigns/task_stream/README.md` has the gap that a pass needs every exit named; it applies here as well (`exits:` in `scenarios.exs`).

## Shared laws

This campaign and the Task streams use `GlaPlus.Laws.result_in/2` for
a caller's possible answers and exits. Both use `live_workers/2` to
limit concurrency, cover a full pool and check how many processes
remain at the end. Task streams skip a fixed prefix of helper starts.

Two other candidates are still specific to this campaign.

- the living supervisor's table names exactly the children that live (`table_right/1`), for any registry or supervisor with a table of pids;
- of two callers one has this answer and the other one that (`one_each/3`).

## Not checked, not finished

- Every scenario finished, on every pair, in both modes. They are small: one supervisor, at most three children, two callers.
- Children that are supervisors, `extra_arguments`, `Task.Supervisor`'s `start_task`, names, `code_change/3`, several nodes, and a call from a child to its own supervisor.
- `intensity_rounded` has no mutant: it fails on the source itself.
- The mutants are made from 1.20's source and ran on 1.20.5 only, most of them sync; `fixed_links` is made from 1.21's.

## Results

27 is Elixir 1.19.7 / OTP 27.3.4.21, 28 is 1.20.5 / 28.5.0.11, 29 is
1.21.0-rc.0 / 29.2.1. Distinct states, and seconds of the whole check. The
count of a failed check is where TLC stopped.

- `start_vs_kill` (1)
  - sync: 27: pass, 102 states, 2.6 s; 28: pass, 102 states, 2.7 s; 29: pass, 102 states, 3.0 s
  - async: 27: pass, 134 states, 2.4 s; 28: pass, 134 states, 2.4 s; 29: pass, 134 states, 3.3 s
- `start_vs_parent_crash` (1)
  - sync: 27: pass, 1021 states, 3.5 s; 28: pass, 1007 states, 3.5 s; 29: pass, 849 states, 3.5 s
  - async: 27: pass, 1967 states, 4.3 s; 28: pass, 1953 states, 3.8 s; 29: pass, 1639 states, 4.5 s
- `start_vs_parent_normal` (1)
  - sync: 27: pass, 546 states, 3.5 s; 28: pass, 534 states, 3.1 s; 29: pass, 458 states, 3.5 s
  - async: 27: pass, 1061 states, 3.7 s; 28: pass, 1049 states, 3.2 s; 29: pass, 952 states, 3.8 s
- `start_vs_stop` (1)
  - sync: 27: pass, 266 states, 3.0 s; 28: pass, 254 states, 2.9 s; 29: pass, 230 states, 3.0 s
  - async: 27: pass, 416 states, 3.2 s; 28: pass, 404 states, 2.7 s; 29: pass, 326 states, 3.6 s
- `start_vs_stop_server` (1)
  - sync: 27: pass, 210 states, 3.0 s; 28: pass, 198 states, 3.0 s; 29: pass, 192 states, 3.2 s
  - async: 27: pass, 316 states, 3.1 s; 28: pass, 304 states, 2.6 s; 29: pass, 280 states, 3.0 s
- `stop_killed` (1)
  - sync: 27: fails left/2, 539 states, 4.8 s; 28: fails left/2, 539 states, 5.3 s; 29: pass, 572 states, 3.5 s
  - async: 27: fails left/2, 1134 states, 6.3 s; 28: fails left/2, 1134 states, 5.8 s; 29: pass, 1187 states, 3.8 s
- `stop_noproc` (1)
  - sync: 27: pass, 4496 states, 4.9 s; 28: pass, 4388 states, 5.1 s; 29: fails Deadlock, 4343 states, 11.2 s
  - async: 27: pass, 17274 states, 17.2 s; 28: pass, 17046 states, 16.0 s; 29: fails Deadlock, 17326 states, 35.9 s
- `stop_two` (1)
  - sync: 27: pass, 705 states, 3.1 s; 28: pass, 691 states, 3.3 s; 29: pass, 591 states, 3.3 s
  - async: 27: pass, 1387 states, 3.7 s; 28: pass, 1373 states, 3.5 s; 29: pass, 1245 states, 4.0 s
- `max_after_down` (2)
  - sync: 27: pass, 30 states, 2.5 s; 28: pass, 30 states, 2.6 s; 29: pass, 30 states, 2.8 s
  - async: 27: fails result_in/3, 51 states, 3.8 s; 28: fails result_in/3, 51 states, 3.9 s; 29: fails result_in/3, 51 states, 4.4 s
- `max_after_noproc` (2)
  - sync: 27: pass, 39 states, 2.2 s; 28: pass, 39 states, 2.6 s; 29: pass, 39 states, 2.7 s
  - async: 27: fails result_in/3, 99 states, 4.0 s; 28: fails result_in/3, 99 states, 4.0 s; 29: fails result_in/3, 99 states, 4.4 s
- `max_racing` (2)
  - sync: 27: pass, 88 states, 2.3 s; 28: pass, 88 states, 2.8 s; 29: pass, 88 states, 2.8 s
  - async: 27: pass, 98 states, 2.3 s; 28: pass, 98 states, 2.4 s; 29: pass, 98 states, 2.7 s
- `max_restarting` (2)
  - sync: 27: pass, 62 states, 5.3 s; 28: pass, 62 states, 2.8 s; 29: pass, 62 states, 2.6 s
  - async: 27: pass, 102 states, 2.2 s; 28: pass, 102 states, 2.3 s; 29: pass, 102 states, 2.9 s
- `max_two` (2)
  - sync: 27: pass, 55 states, 2.1 s; 28: pass, 55 states, 2.8 s; 29: pass, 55 states, 2.6 s
  - async: 27: pass, 55 states, 2.2 s; 28: pass, 55 states, 2.3 s; 29: pass, 55 states, 3.4 s
- `max_vs_restart` (2)
  - sync: 27: pass, 94 states, 2.1 s; 28: pass, 94 states, 2.8 s; 29: pass, 94 states, 2.4 s
  - async: 27: pass, 102 states, 2.2 s; 28: pass, 102 states, 2.3 s; 29: pass, 102 states, 2.7 s
- `intensity` (3)
  - sync: 27: pass, 136 states, 2.5 s; 28: pass, 136 states, 2.7 s; 29: pass, 122 states, 2.5 s
  - async: 27: pass, 203 states, 2.5 s; 28: pass, 203 states, 2.4 s; 29: pass, 157 states, 3.4 s
- `intensity_apart` (3)
  - sync: 27: pass, 85 states, 2.2 s; 28: pass, 85 states, 2.9 s; 29: pass, 85 states, 2.8 s
  - async: 27: pass, 150 states, 2.3 s; 28: pass, 150 states, 2.4 s; 29: pass, 150 states, 3.0 s
- `intensity_rounded` (3)
  - sync: 27: fails left/2, 58 states, 3.8 s; 28: fails left/2, 58 states, 4.5 s; 29: fails left/2, 58 states, 4.4 s
  - async: 27: fails left/2, 101 states, 3.7 s; 28: fails left/2, 101 states, 4.1 s; 29: fails left/2, 101 states, 4.7 s
- `restarts_permanent` (3)
  - sync: 27: pass, 230 states, 2.4 s; 28: pass, 222 states, 2.8 s; 29: pass, 206 states, 2.8 s
  - async: 27: pass, 1240 states, 3.2 s; 28: pass, 1212 states, 3.2 s; 29: pass, 1066 states, 3.4 s
- `restarts_temporary` (3)
  - sync: 27: pass, 86 states, 2.4 s; 28: pass, 86 states, 2.7 s; 29: pass, 86 states, 2.7 s
  - async: 27: pass, 478 states, 2.7 s; 28: pass, 478 states, 2.6 s; 29: pass, 478 states, 3.4 s
- `restarts_transient` (3)
  - sync: 27: pass, 122 states, 2.5 s; 28: pass, 120 states, 2.8 s; 29: pass, 116 states, 2.8 s
  - async: 27: pass, 766 states, 2.8 s; 28: pass, 756 states, 2.8 s; 29: pass, 700 states, 3.3 s
- `start_vs_give_up` (3)
  - sync: 27: pass, 414 states, 2.6 s; 28: pass, 414 states, 3.0 s; 29: pass, 358 states, 3.3 s
  - async: 27: pass, 648 states, 2.9 s; 28: pass, 648 states, 2.9 s; 29: pass, 464 states, 3.4 s
- `term_report` (4)
  - sync: 27: pass, 244 states, 2.5 s; 28: pass, 232 states, 2.8 s; 29: pass, 196 states, 2.9 s
  - async: 27: fails result_in/3, 649 states, 4.7 s; 28: fails result_in/3, 625 states, 4.6 s; 29: pass, 350 states, 3.0 s
- `term_restarting` (4)
  - sync: 27: pass, 58 states, 2.3 s; 28: pass, 58 states, 2.6 s; 29: pass, 58 states, 2.8 s
  - async: 27: pass, 104 states, 2.5 s; 28: pass, 104 states, 2.3 s; 29: pass, 106 states, 2.7 s
- `term_twice` (4)
  - sync: 27: pass, 173 states, 2.6 s; 28: pass, 163 states, 2.7 s; 29: pass, 147 states, 2.8 s
  - async: 27: pass, 258 states, 2.5 s; 28: pass, 248 states, 2.5 s; 29: pass, 199 states, 3.1 s
- `term_unlinked` (4)
  - sync: 27: pass, 234 states, 2.8 s; 28: pass, 216 states, 2.7 s; 29: pass, 210 states, 3.5 s
  - async: 27: pass, 728 states, 2.9 s; 28: pass, 704 states, 3.0 s; 29: pass, 437 states, 3.2 s
- `term_vs_crash` (4)
  - sync: 27: pass, 240 states, 2.9 s; 28: pass, 228 states, 2.8 s; 29: pass, 196 states, 3.3 s
  - async: 27: pass, 636 states, 2.8 s; 28: pass, 612 states, 2.7 s; 29: pass, 346 states, 3.2 s
- `term_vs_normal` (4)
  - sync: 27: pass, 224 states, 2.5 s; 28: pass, 212 states, 2.8 s; 29: pass, 180 states, 2.9 s
  - async: 27: pass, 620 states, 2.9 s; 28: pass, 596 states, 2.7 s; 29: pass, 330 states, 3.3 s
- `bad_starts` (5)
  - sync: 27: pass, 28 states, 2.2 s; 28: pass, 28 states, 2.5 s; 29: pass, 28 states, 3.5 s
  - async: 27: pass, 3440 states, 4.9 s; 28: pass, 3440 states, 4.5 s; 29: pass, 3440 states, 5.4 s
- `term_brutal` (5)
  - sync: 27: pass, 41 states, 2.4 s; 28: pass, 41 states, 2.4 s; 29: pass, 34 states, 2.7 s
  - async: 27: pass, 64 states, 2.2 s; 28: pass, 64 states, 2.2 s; 29: pass, 41 states, 3.0 s
- `term_slow` (5)
  - sync: 27: pass, 185 states, 2.6 s; 28: pass, 179 states, 2.6 s; 29: pass, 196 states, 3.5 s
  - async: 27: fails no_leftover_timers, 230 states, 4.3 s; 28: pass, 278 states, 2.4 s; 29: pass, 331 states, 2.9 s
- `term_slow_two` (5)
  - sync: 27: pass, 413 states, 2.9 s; 28: pass, 395 states, 2.7 s; 29: pass, 398 states, 3.1 s
  - async: 27: fails no_leftover_timers, 590 states, 5.2 s; 28: pass, 627 states, 2.7 s; 29: pass, 618 states, 3.4 s
- `term_slow_two_race` (5)
  - sync: 27: pass, 1538 states, 3.5 s; 28: pass, 1494 states, 3.2 s; 29: pass, 1616 states, 4.0 s
  - async: 27: fails NoCrash, 4395 states, 8.9 s; 28: pass, 2502 states, 3.7 s; 29: pass, 2844 states, 4.4 s
- `term_stubborn` (5)
  - sync: 27: pass, 63 states, 2.3 s; 28: pass, 61 states, 2.3 s; 29: pass, 56 states, 2.9 s
  - async: 27: pass, 90 states, 2.2 s; 28: pass, 88 states, 2.3 s; 29: pass, 70 states, 2.5 s
- `look_after_end` (6)
  - sync: 27: pass, 26 states, 2.1 s; 28: pass, 26 states, 2.3 s; 29: pass, 26 states, 2.8 s
  - async: 27: fails result_in/3, 50 states, 3.7 s; 28: fails result_in/3, 50 states, 3.9 s; 29: fails result_in/3, 50 states, 4.2 s
- `look_after_noproc` (6)
  - sync: 27: pass, 35 states, 2.4 s; 28: pass, 35 states, 2.3 s; 29: pass, 35 states, 2.7 s
  - async: 27: fails result_in/3, 97 states, 4.2 s; 28: fails result_in/3, 97 states, 4.0 s; 29: fails result_in/3, 97 states, 4.5 s
- `look_restarting` (6)
  - sync: 27: pass, 76 states, 2.4 s; 28: pass, 76 states, 2.4 s; 29: pass, 76 states, 2.7 s
  - async: 27: fails result_in/3, 152 states, 4.0 s; 28: fails result_in/3, 152 states, 4.0 s; 29: fails result_in/3, 152 states, 4.9 s
- `look_starts` (6)
  - sync: 27: pass, 298 states, 2.6 s; 28: pass, 298 states, 2.5 s; 29: pass, 298 states, 3.6 s
  - async: 27: pass, 298 states, 2.5 s; 28: pass, 298 states, 3.2 s; 29: pass, 298 states, 3.3 s

## Mutants

Two additional controls exercise the strengthened properties. In
`max_racing`, `first_only` refuses to reuse a slot. The required `both`
end is then unreachable (`NOT_COVERED`). In `look_starts`, `duplicate_pid`
substitutes two copies of one entry for two different children. It must
violate `seen/1` even though the count is right.

Original counterexamples before these two extra controls:

- 28, `start_vs_stop` (sync) with `no_stop`: fails left/2, 142 states, 4.1 s
- 28, `start_vs_stop_server` (sync) with `no_stop`: fails left/2, 114 states, 4.0 s
- 28, `start_vs_parent_normal` (sync) with `no_stop`: fails left/2, 158 states, 3.9 s
- 28, `start_vs_parent_crash` (sync) with `no_stop`: fails left/2, 279 states, 4.1 s
- 28, `stop_two` (sync) with `no_wait`: fails left/2, 676 states, 4.7 s
- 28, `stop_two` (sync) with `never_killed`: fails Deadlock, 689 states, 4.8 s
- 28, `start_vs_kill` (sync) with `no_link`: fails left/2, 119 states, 4.0 s
- 28, `stop_noproc` (async) with `no_monitor`: fails Deadlock, 2574 states, 15.7 s
- 28, `max_two` (sync) with `one_more`: fails at_most/2, 34 states, 4.1 s
- 28, `max_racing` (sync) with `one_more`: fails at_most/2, 35 states, 4.2 s
- 28, `max_after_down` (sync) with `place_kept`: fails result_in/3, 26 states, 3.9 s
- 28, `max_after_noproc` (sync) with `place_kept_normal`: fails table_right/1, 30 states, 5.1 s
- 28, `max_restarting` (sync) with `restarting_not_counted`: fails result_in/3, 116 states, 6.5 s
- 28, `max_vs_restart` (sync) with `restart_later`: fails at_most/2, 109 states, 5.3 s
- 28, `restarts_permanent` (sync) with `permanent_ends`: fails result_in/3, 188 states, 5.7 s
- 28, `restarts_transient` (sync) with `shutdown_restarts`: fails result_in/3, 154 states, 5.9 s
- 28, `restarts_temporary` (sync) with `temporary_restarts`: fails result_in/3, 120 states, 5.4 s
- 28, `intensity` (sync) with `one_restart_more`: fails started/2, 172 states, 5.5 s
- 28, `intensity` (sync) with `gives_up_alone`: fails left/2, 98 states, 5.3 s
- 28, `start_vs_give_up` (sync) with `gives_up_alone`: fails left/2, 261 states, 6.4 s
- 28, `intensity_apart` (sync) with `no_window`: fails result_in/3, 62 states, 5.3 s
- 28, `term_vs_crash` (sync) with `still_a_child`: fails terminated/1, 178 states, 5.4 s
- 28, `term_vs_crash` (sync) with `always_ok`: fails terminated/1, 204 states, 5.3 s
- 28, `term_vs_normal` (sync) with `no_monitor`: fails Deadlock, 206 states, 5.8 s
- 28, `term_twice` (sync) with `always_ok`: fails one_each/3, 159 states, 5.3 s
- 28, `term_restarting` (sync) with `still_a_child`: fails ended_for_good/1, 64 states, 5.0 s
- 28, `term_unlinked` (sync) with `no_monitor`: fails Deadlock, 247 states, 5.5 s
- 28, `term_report` (sync) with `reason_dropped`: fails result_in/3, 215 states, 5.3 s
- 28, `bad_starts` (sync) with `failure_kept`: fails result_in/3, 28 states, 5.4 s
- 28, `term_stubborn` (sync) with `never_killed`: fails Deadlock, 57 states, 5.7 s
- 28, `term_brutal` (sync) with `not_brutal`: fails Deadlock, 42 states, 5.5 s
- 28, `term_slow` (sync) with `timer_left`: fails no_leftover_timers, 63 states, 5.7 s
- 28, `term_slow_two` (sync) with `timer_left`: fails no_leftover_timers, 233 states, 5.5 s
- 28, `term_slow_two_race` (async) with `timer_1_19`: fails NoCrash, 4395 states, 10.8 s
- 28, `look_starts` (sync) with `counted_twice`: fails seen/1, 293 states, 5.7 s
- 28, `look_after_end` (sync) with `place_kept_normal`: fails result_in/3, 26 states, 5.4 s
- 28, `look_after_noproc` (sync) with `place_kept_normal`: fails table_right/1, 30 states, 5.0 s
- 28, `look_restarting` (sync) with `restarting_active`: fails result_in/3, 76 states, 5.7 s

Copies that are no mutants, but repairs:

- 28, `stop_killed` (sync) with `fixed_link`: pass, 590 states, 3.9 s
- 28, `stop_killed` (async) with `fixed_link`: pass, 1241 states, 4.2 s
- 29, `stop_noproc` (async) with `fixed_links`: pass, 17353 states, 18.5 s
