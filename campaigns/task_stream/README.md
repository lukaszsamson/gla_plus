# Elixir's `Task.async_stream`, checked from its own source

A campaign run by choice. It is no part of the test suite, of
`scripts/check.sh` or of the matrix. The code under check is the installed
Elixir's `Task.Supervised.stream/7` with its helper processes
(`task_stream: :source`), reached through `Task.async_stream`,
`Task.Supervisor.async_stream` and `Task.Supervisor.async_stream_nolink`.
"The helper" below is the process that Elixir calls the monitor process: it
starts the tasks, holds the timers and tells the caller what became of them.
"The enforcer" is the process that stands by while the helper unlinks and
kills a task whose time is up.

## Running it

    sh campaigns/task_stream/run.sh 28 6            # everything on Elixir 1.20.5 / OTP 28, 6 at a time
    MUTANTS=no STREAMS=source sh campaigns/task_stream/run.sh 27 6
    MUTANTS=no STREAMS=source sh campaigns/task_stream/run.sh 29 6
    sh campaigns/task_stream/one.sh 28 300 max_children source sync     # one scenario
    MUTANTS=only sh campaigns/task_stream/run.sh 28 6
    elixir campaigns/task_stream/compare.exs _gla/task_stream/28        # source against written model
    elixir campaigns/task_stream/beam/max_children_hang.exs             # no dependencies

`one.sh` does not compile: it uses the build that `run.sh` makes, so run
`run.sh` for that release once first.

One line for each check: property and name, mode, verdict, distinct states,
seconds, number of different ends. The report with the trace is in
`_gla/task_stream/OTP/NAME.MODE.txt`. "sync" is `async_signals: false`,
"async" is `async_signals: true`.

- `client.ex`: the callers (`TS.C`) and the laws (`TS.P`)
- `scenarios.exs`: the scenarios, each with the number of its property
- `mutants.exs`, `mutants.txt`: broken copies of `Task.Supervised` (made from 1.20's source) and which scenario has to catch each
- `beam/`: standalone scripts
- `gaps/`: the smallest scenario of a GLA+ gap

## What was checked

1. One result for each element or an exit; input order; a permutation with `ordered: false`: `ordered3`, `unordered3`, `crash_trapping`, `crash_linked`, `nolink_crash`.
2. At most `max_concurrency` tasks alive, in every state: `ordered3`, `unordered3`, `four`, `four_unordered`, `nolink3`, `kill_replace` (a task that timed out is dead before its successor starts).
3. An answer against the timeout, with time passing at any moment: `race1_kill`, `race2_kill`, `race1_exit`, `race1_nolink`; the element that hangs and no other gets `{:exit, :timeout}`: `hang_kill`, `hang_exit`; what is left when the exit is caught: `timeout_caught_left`, `timeout_caught_mail`.
4. The consumer stops early (`Enum.take`, `Stream.take`, a throw, a throw in the input, a suspended stream that is halted): `take1`, `take1_timer`, `take1_racing`, `take1_nolink`, `stream_take1`, `consumer_raises`, `consumer_raises_unordered`, `input_raises`, `suspended_halted`. Nothing left: no process, monitor, timer or message.
5. The owner is killed or ends, the helper is killed, at any moment: `owner_killed`, `owner_shutdown`, `owner_killed_sup_link`, `owner_killed_nolink`, `owner_killed_nolink_timeout`, `suspended_owner_ends`, `timeout_caught_ends`, `helper_killed`, `helper_killed_sup_link`, `helper_killed_nolink`, `helper_killed_timeout` (the window between unlink and kill).
6. A full supervisor, a supervisor killed at any moment, `zip_input_on_exit`: `max_children`, `max_children_hanging`, `sup_dies`, `sup_dies_link`, `zip_crash`, `hang_kill_zip`.
7. Messages of others stay (a `:DOWN`, an `:EXIT`, tuples that look like the stream's own): `foreign`, `foreign_down`, `foreign_exit`.

## Findings: Elixir's behaviour, confirmed on the BEAM

The counts are from one macOS arm64 machine with 12 schedulers, partly under
other load. Read them as "it happens", not as rates.

### A full Task.Supervisor can hang the caller for ever

`max_children`, sync, is a deadlock in all three versions. The supervisor
refuses the second task (`max_children: 1`, `max_concurrency: 2`). The helper
tells the caller and waits in `stream_waiting_for_stop_loop/2`. The first task
ends. That loop takes its `:DOWN` and forgets it. The caller's `:stop` comes,
and `handle_stop_or_parent_down/3` waits for the `:DOWN` of every running
task, the first one included. The helper never ends, and the caller waits for
the helper in `stream_close/1`. The documented result is the `RuntimeError`
"reached the maximum number of tasks".

`beam/max_children_hang.exs`: default mailboxes, tasks that return at once.
Each caller had a second to answer, and the script stops a row after 10 hangs.
Callers that hung / that got the documented raise, for three lengths of task:

- 1.19.7 / 27: 10/6, 10/14, 10/4
- 1.20.5 / 28: 10/6, 10/7, 10/5
- 1.21.0-rc.0 / 29: 8/7, 6/6, 8/5

In all the other streams both tasks ran. A hung caller that is killed leaves
its helper behind: the helper traps exits by then and does not look at the
owner's `:DOWN` (as many helpers left as callers hung, every time). The loop
is the same in the reference checkout of Elixir's main branch (deaff30e5).

The copy `fixed_max_children` takes a task out of the running ones when its
`:DOWN` comes in that loop. With it the scenario passes (sync, 767 states).

### 1.19 and 1.20: a crash reason is lost, `{:exit, :noproc}` for `exit(:boom)`

`crash_trapping`, `zip_crash` and `nolink_crash`, async, fail on 1.19 and 1.20
and pass on 1.21. The helper starts a task and then asks for a monitor. The
caller's work can reach the task, and the task can end, before the request
arrives, so the monitor says `:noproc`.

`beam/crash_reason_lost.exs 10`, default mailboxes, tasks that all
`exit(:boom)`, `:noproc` / `:boom`:

- 1.19.7 / 27: linked 2,115 / 3,223,753; nolink 954 / 537,522
- 1.20.5 / 28: linked 1,877 / 3,480,783; nolink 915 / 545,009
- 1.21.0-rc.0 / 29: linked 0 / 3,680,688; nolink 0 / 541,344

Version 1.21 already has the repair (`spawn_link_monitor/2`, and a task under a
supervisor that announces itself after it is monitored).

### After a caught timeout the stream is not closed

With `on_timeout: :exit` the caller exits without stopping the helper. If the
caller catches the exit:

- the helper stays, linked to the caller and monitoring it, for the caller's life (`timeout_caught_left`);
- the other tasks run on until their own timeouts, and their messages arrive in the caller's mailbox (`timeout_caught_mail`);
- if the caller then ends with `:normal`, the tasks still running are not ended and nobody has their timers any more (`timeout_caught_ends`).

`beam/timeout_caught.exs`, 50 callers for each question, on 1.19.7 / 1.20.5 / 1.21.0-rc.0:

- a stray `{:timed_out, _, :killed}` in the mailbox: 47 / 50 / 50
- the helper still there after 300 ms: 50 / 50 / 50
- the caller ended with `:normal`, a task with `timeout: 100` alive 500 ms later: 46 / 50 / 50

The documentation says that the caller exits. It says nothing of a caller that
catches the exit. The stdlib spike has this scenario as `timeout_exit`; it is a
counterexample there too, not a pass.

### A normal end of the owner does not end the tasks

`suspended_owner_ends`: a process suspends a stream, drops it and ends with
`:normal`. The helper passes the reason on with `Process.exit(pid, :normal)`,
which a task ignores, and ends with `:normal` itself, which a link ignores.
The task outlives its owner, without its timeout.

`beam/suspended_owner_ends.exs`, tasks with `timeout: 100` alive 500 ms later:

- owner ended with `:normal`: 97, 100 and 100 of 100 (1.19.7, 1.20.5, 1.21.0-rc.0)
- owner ended with `:shutdown`: 0, 0 and 0 of 100

The documentation promises the end of the tasks for "a failure in the caller
process", and a normal end is none. This is a gap more than a contradiction.

### Tasks of `async_stream_nolink` outlive their owner, and their timeout

`owner_killed_nolink`, `owner_killed_nolink_timeout`, `helper_killed_nolink`.
That the tasks are not linked is documented. That `timeout:` is not enforced
once the owner or the helper is gone is not said. A task that had no work yet
ends by itself (it monitors the owner, or gives up after 5000 ms).

`beam/nolink_outlives.exs`, tasks with `timeout: 100, on_timeout: :kill_task`
alive 500 ms after the kill, the same on all three pairs:

- `async_stream`: owner killed 0 of 100, helper killed 0 of 100
- `async_stream_nolink`: owner killed 100 of 100, helper killed 100 of 100

### A task's `:down` before its reply (known before this campaign)

`{:exit, :normal}` for a value, or a `MatchError` in `stream_reduce/7`. The
model finds it async with `nolink_crash`, `max_children` and `take1_nolink`
on 1.19 and 1.20, and with the copy `late_reply` (see "GLA+ gaps") sync.
`beam/late_reply.exs`, `off_heap` callers, odd outcomes / streams. Rows with
default mailboxes had none.

- 1.19.7: list 1 / 130,324 and 0 / 520,195; take 0 / 981,583; timeout 0 / 121,182; timeout0 4 / 318,010
- 1.20.5: list 0 / 141,559 and 2 / 847,455; timeout 0 / 112,805; timeout0 2 / 339,266
- 1.21.0-rc.0: list 1 / 127,598 and 0 / 496,504; take 1 / 457,085; timeout 0 / 69,006; timeout0 0 / 161,907

## Counterexamples of the model that the BEAM did not show

- A reply that arrives after the stream was closed stays in the caller's mailbox (`race1_nolink`, async; also the end of a stream that `Enum.take` closed). `beam/late_reply.exs` looks for it in the rows take, timeout and timeout0: not reproduced in the runs above on any pair.
- 1.21 only: the task's own `{:spawned, _, _}` arrives after `:timed_out` and after the stream was closed, and stays in the mailbox (`race1_nolink`, async). Not reproduced (row timeout0: 305,375 streams with default mailboxes, 161,907 with `off_heap`).

## What held

No counterexample to these, apart from the findings above, in every mode that finished:

- never more than `max_concurrency` tasks alive;
- a timeout and an answer at the same moment give one of the two, once, for that element, and the task is dead (on one node, linked);
- every early stop leaves no task, helper, monitor, timer or message;
- linked tasks end with an owner or a helper that is killed at any moment, and with the enforcer also when the helper is killed between unlink and kill (without it, the mutant `no_enforcer`, a task survives);
- a supervisor killed at any moment gives a value or an exit for each element, or ends the stream, and never a hang;
- messages of others are left alone.

## Source against the written model

Since this was run (step 190), the written model monitors a linked task as
the running Elixir does: on 1.19 and 1.20 by a request after `spawn_link`.
So the first sentence below and the row of `crash_trapping` and `zip_crash`
describe the model before that change, and the model's state counts for
linked streams on 1.20 under "State counts and times" are from before it
too. The campaign was not run again.

Every scenario ran with both on 1.20.5; on 1.21.0-rc.0 those that end soon.
The written model starts linked tasks as 1.21 does (monitored from the
start), on every version. The differences:

- `helper_killed_timeout`, sync and async, both versions: the source passes, the written model has a counterexample (the task is alive after the helper was killed between unlink and kill). The model has no enforcer; its documentation says so.
- `suspended_halted`, `suspended_owner_ends`, sync and async, both versions: the written model stops as unsupported (a suspended stream); its documentation says so.
- `crash_trapping` and `zip_crash`, async, 1.20: only the source ends with `{:exit, :noproc}`. With the default model a user on 1.19 or 1.20 is not told of that outcome, which the BEAM has. None on 1.21.
- `nolink_crash` and `max_children`, async, 1.20: the same ends, but for the map inside the `MatchError` (1.20 keeps the task's pid in it, the model does not).
- `take1_nolink`, async, 1.20: both have the `MatchError`; the sets of ends are not known (not finished in 450 s).
- All others that finished: the same verdict and the same set of ends.

Not compared, because one or both did not finish: async `nolink3`,
`race2_kill`, `sup_dies`, `sup_dies_link`, `foreign` on 1.20.

## GLA+ gaps

The first three were taken up in step 190: the guide says what
`async_signals` does not delay, the vacuous result names `expect_exit:`, and
the reason of a failed law with arguments shows the results and states of the
view. They are left here as they were found.

- **A message is in the mailbox when it is sent, also with `async_signals: true`** (unless a signal of the same sender is still on its way). So `ordered3` with linked tasks passes exhaustively, async, on all versions, and yet the BEAM has `{:exit, :normal}` for an `off_heap` caller. The manifest of a run says so ("off_heap queues ... are not covered"); the guide's text on `async_signals` does not. Smallest case: `gaps/relay.exs`, a pass with the one end `:direct`; `beam/relay.exs 30` saw `:relayed` first 2 times in 3,049,605 (1.19.7), 4 in 2,107,641 (1.20.5) and 0 in 2,804,252 (1.21.0-rc.0) with `off_heap`, never with the default. The copy `late_reply` stands in for it here. Since step 200 there is `async_signals: :all` (`all` in place of `async` for `check.exs` and `one.sh`), with which messages inside a node are on their way too:
  - `gaps/relay.exs` with it ends with `:direct` and with `:relayed`.
  - `ordered3` with linked tasks, source: `NoCrash` fails with the `MatchError` in `stream_reduce/7` on 1.19.7 and 1.20.5 (35,182 states, 76 s) and on 1.21.0-rc.0 (5,473 states, 16 s). All ends on 1.21.0-rc.0 (`TS_ENDS=1`, 48,937 states, 42 s): 28, among them `{:exit, :normal}` for any of the three values, and 20 with the `MatchError`. With `async` it passes on all three.
  - `nolink_crash` and `take1_nolink` on 1.21.0-rc.0, which pass with `async`: the `MatchError` (15,435 states, 38 s; 27,295 states, 66 s).
  - The copy `late_reply` is not needed for these; the runs above with it are left as they were.
- **A pass needs every exit named.** With `allow_crash: true` and a task that is killed, a check whose laws all hold is `INCONCLUSIVE vacuous: no run reaches a successful terminal state (probe: :no_error)`. The text does not say that an exit missing from `expect_exit:` is why. Smallest case: `campaigns/stdlib_spike/async_stream/halted.exs` with `allow_crash: true` in place of `expect_exit:`. And `expect_exit:` cannot name a reason that holds a pid or a call's arguments, such as the helper's `{:noproc, {GenServer, :call, _}}`.
- **The reason of a failed law with arguments shows the arguments and not the view.** "it was given [[ok: [ok: 1], ok: [exit: :timeout]]]" is what was allowed; the value that broke the law has to be looked up in the trace.

## Not finished

- async on 1.20: `nolink3`, `race2_kill`, `sup_dies`, `sup_dies_link`, `foreign`: no result in 450 s of TLC. `foreign_down` and `foreign_exit` are smaller halves of `foreign` that finish. `nolink3` finishes on 1.21.
- 3000 random runs of depth 300 (`TS_RANDOM=3000`): `nolink3` has a counterexample (`result_in`, the `:noproc`/late reply above); `race2_kill` none; `sup_dies` and `sup_dies_link` none, but no run ended well, so that says little.
- On 1.19 and 1.21 the async runs of `four`, `four_unordered`, `race2_kill` and `sup_dies*` were not started, nor `nolink3` async on 1.19.
- Streams on several nodes, tasks that trap exits, a stream zipped by `Stream.zip/2` itself (only its suspension).

## State counts and times

27 is Elixir 1.19.7 / OTP 27.3.4.21, 28 is 1.20.5 / 28.5.0.11, 29 is
1.21.0-rc.0 / 29.2.1. Distinct states, and seconds of the whole check with 5
to 7 checks at a time. The stream code of 1.19.7 and 1.20.5 is the same, and
so are the counts. The count of a failed check is where TLC stopped.

- `crash_linked` (1)
  - source-sync: 27: pass, 341 states, 5.7 s; 28: pass, 341 states, 6.6 s; 29: pass, 305 states, 5.7 s
  - source-async: 27: pass, 2725 states, 8.9 s; 28: pass, 2725 states, 10.1 s; 29: pass, 565 states, 4.7 s
  - model-sync: 28: pass, 304 states, 6.0 s; 29: pass, 304 states, 4.1 s
  - model-async: 28: pass, 564 states, 6.7 s; 29: pass, 564 states, 4.7 s
- `crash_trapping` (1)
  - source-sync: 27: pass, 447 states, 6.2 s; 28: pass, 447 states, 6.8 s; 29: pass, 423 states, 5.4 s
  - source-async: 27: fails result_in/2, 5924 states, 24.2 s; 28: fails result_in/2, 5924 states, 26.3 s; 29: pass, 919 states, 5.4 s
  - model-sync: 28: pass, 422 states, 4.7 s; 29: pass, 422 states, 4.3 s
  - model-async: 28: pass, 918 states, 6.6 s; 29: pass, 918 states, 4.7 s
- `nolink_crash` (1)
  - source-sync: 27: pass, 1120 states, 7.2 s; 28: pass, 1120 states, 7.6 s; 29: pass, 1073 states, 6.6 s
  - source-async: 27: fails NoCrash, 32154 states, 126.5 s; 28: fails NoCrash, 32154 states, 124.6 s; 29: pass, 16404 states, 26.9 s
  - model-sync: 28: pass, 1119 states, 7.0 s; 29: pass, 1072 states, 4.7 s
  - model-async: 28: fails NoCrash, 32152 states, 106.2 s; 29: pass, 16402 states, 25.9 s
- `ordered3` (1)
  - source-sync: 27: pass, 2185 states, 8.6 s; 28: pass, 2185 states, 9.1 s; 29: pass, 2077 states, 8.0 s
  - source-async: 27: pass, 38705 states, 83.3 s; 28: pass, 38705 states, 86.1 s; 29: pass, 3584 states, 9.8 s
  - model-sync: 28: pass, 2076 states, 7.4 s; 29: pass, 2076 states, 6.0 s
  - model-async: 28: pass, 3583 states, 10.1 s; 29: pass, 3583 states, 8.9 s
- `unordered3` (1)
  - source-sync: 27: pass, 2258 states, 8.6 s; 28: pass, 2258 states, 9.4 s; 29: pass, 2150 states, 8.2 s
  - source-async: 27: pass, 39569 states, 83.3 s; 28: pass, 39569 states, 88.2 s; 29: pass, 3681 states, 10.1 s
  - model-sync: 28: pass, 2149 states, 8.3 s; 29: pass, 2149 states, 6.1 s
  - model-async: 28: pass, 3680 states, 11.6 s; 29: pass, 3680 states, 9.1 s
- `four` (2)
  - source-sync: 27: pass, 4413 states, 11.0 s; 28: pass, 4413 states, 11.5 s; 29: pass, 4185 states, 10.3 s
  - source-async: 28: pass, 133553 states, 269.4 s
  - model-sync: 28: pass, 4184 states, 10.6 s
  - model-async: 28: pass, 7227 states, 16.4 s
- `four_unordered` (2)
  - source-sync: 27: pass, 5366 states, 12.3 s; 28: pass, 5366 states, 12.6 s; 29: pass, 5098 states, 11.2 s
  - source-async: 28: pass, 169857 states, 328.6 s
  - model-sync: 28: pass, 5097 states, 12.1 s
  - model-async: 28: pass, 8724 states, 19.6 s
- `kill_replace` (2)
  - source-sync: 27: pass, 456 states, 5.1 s; 28: pass, 456 states, 4.8 s; 29: pass, 468 states, 5.7 s
  - source-async: 27: pass, 1309 states, 7.6 s; 28: pass, 1309 states, 10.8 s; 29: pass, 1025 states, 5.4 s
  - model-sync: 28: pass, 131 states, 5.1 s; 29: pass, 131 states, 3.8 s
  - model-async: 28: pass, 182 states, 6.5 s; 29: pass, 182 states, 3.9 s
- `nolink3` (2)
  - source-sync: 27: pass, 5739 states, 12.9 s; 28: pass, 5739 states, 12.5 s; 29: pass, 5583 states, 13.2 s
  - source-async: 28: not finished (450 s); 29: pass, 90488 states, 172.7 s
  - model-sync: 28: pass, 5738 states, 12.9 s
  - model-async: 28: not finished (450 s)
- `hang_exit` (3)
  - source-sync: 27: pass, 391 states, 5.5 s; 28: pass, 391 states, 4.8 s; 29: pass, 423 states, 5.4 s
  - source-async: 27: pass, 1608 states, 8.3 s; 28: pass, 1608 states, 8.8 s; 29: pass, 688 states, 5.2 s
  - model-sync: 28: pass, 286 states, 5.4 s; 29: pass, 286 states, 3.8 s
  - model-async: 28: pass, 384 states, 7.8 s; 29: pass, 384 states, 4.2 s
- `hang_kill` (3)
  - source-sync: 27: pass, 425 states, 6.9 s; 28: pass, 425 states, 5.1 s; 29: pass, 457 states, 5.8 s
  - source-async: 27: pass, 1759 states, 8.3 s; 28: pass, 1759 states, 9.7 s; 29: pass, 839 states, 4.9 s
  - model-sync: 28: pass, 288 states, 5.1 s; 29: pass, 288 states, 3.5 s
  - model-async: 28: pass, 389 states, 5.9 s; 29: pass, 389 states, 4.4 s
- `race1_exit` (3)
  - source-sync: 27: pass, 1266 states, 7.8 s; 28: pass, 1266 states, 5.4 s; 29: pass, 1267 states, 6.4 s
  - source-async: 27: pass, 3946 states, 12.0 s; 28: pass, 3946 states, 12.2 s; 29: pass, 3707 states, 7.9 s
  - model-sync: 28: pass, 379 states, 4.8 s; 29: pass, 379 states, 3.5 s
  - model-async: 28: pass, 661 states, 6.1 s; 29: pass, 661 states, 4.2 s
- `race1_kill` (3)
  - source-sync: 27: pass, 1300 states, 7.1 s; 28: pass, 1300 states, 6.0 s; 29: pass, 1301 states, 8.2 s
  - source-async: 27: pass, 4097 states, 12.2 s; 28: pass, 4097 states, 11.8 s; 29: pass, 3858 states, 8.1 s
  - model-sync: 28: pass, 381 states, 5.0 s; 29: pass, 381 states, 3.6 s
  - model-async: 28: pass, 666 states, 6.8 s; 29: pass, 666 states, 4.1 s
- `race1_nolink` (3)
  - source-sync: 27: pass, 9133 states, 13.6 s; 28: pass, 9133 states, 11.4 s; 29: pass, 16783 states, 19.2 s
  - source-async: 27: fails no_stray_messages, 37973 states, 148.8 s; 28: fails no_stray_messages, 37973 states, 148.0 s; 29: fails no_stray_messages, 78519 states, 173.7 s
  - model-sync: 28: pass, 2654 states, 7.1 s; 29: pass, 4842 states, 6.9 s
  - model-async: 28: fails no_stray_messages, 11908 states, 35.6 s; 29: fails no_stray_messages, 14373 states, 33.0 s
- `race2_kill` (3)
  - source-sync: 27: pass, 449522 states, 297.2 s; 28: pass, 449522 states, 368.2 s; 29: pass, 450471 states, 302.3 s
  - source-async: 28: not finished (450 s)
  - model-sync: 28: pass, 36123 states, 32.5 s
  - model-async: 28: pass, 103866 states, 121.2 s
- `timeout_caught_left` (3)
  - source-sync: 27: fails left/2, 7670 states, 20.8 s; 28: fails left/2, 7670 states, 19.1 s; 29: fails left/2, 7681 states, 19.4 s
  - source-async: 27: fails left/2, 38924 states, 124.4 s; 28: fails left/2, 38924 states, 125.0 s; 29: fails left/2, 38613 states, 87.6 s
  - model-sync: 28: fails left/2, 452 states, 7.5 s; 29: fails left/2, 452 states, 6.1 s
  - model-async: 28: fails left/2, 637 states, 9.3 s; 29: fails left/2, 637 states, 7.6 s
- `timeout_caught_mail` (3)
  - source-sync: 27: fails no_stray_messages, 7670 states, 21.9 s; 28: fails no_stray_messages, 7670 states, 18.9 s; 29: fails no_stray_messages, 7681 states, 18.6 s
  - source-async: 27: fails no_stray_messages, 38924 states, 124.3 s; 28: fails no_stray_messages, 38924 states, 110.8 s; 29: fails no_stray_messages, 38613 states, 87.6 s
  - model-sync: 28: fails no_stray_messages, 452 states, 7.5 s; 29: fails no_stray_messages, 452 states, 6.7 s
  - model-async: 28: fails no_stray_messages, 637 states, 9.6 s; 29: fails no_stray_messages, 637 states, 7.8 s
- `consumer_raises` (4)
  - source-sync: 27: pass, 379 states, 7.6 s; 28: pass, 379 states, 6.4 s; 29: pass, 351 states, 6.6 s
  - source-async: 27: pass, 2020 states, 10.8 s; 28: pass, 2020 states, 8.8 s; 29: pass, 482 states, 4.7 s
  - model-sync: 28: pass, 350 states, 4.7 s; 29: pass, 350 states, 3.9 s
  - model-async: 28: pass, 481 states, 5.4 s; 29: pass, 481 states, 4.6 s
- `consumer_raises_unordered` (4)
  - source-sync: 27: pass, 379 states, 7.3 s; 28: pass, 379 states, 7.2 s; 29: pass, 351 states, 6.6 s
  - source-async: 27: pass, 2020 states, 11.3 s; 28: pass, 2020 states, 9.1 s; 29: pass, 482 states, 4.4 s
  - model-sync: 28: pass, 350 states, 5.8 s; 29: pass, 350 states, 4.3 s
  - model-async: 28: pass, 481 states, 5.4 s; 29: pass, 481 states, 4.6 s
- `input_raises` (4)
  - source-sync: 27: pass, 98 states, 7.1 s; 28: pass, 98 states, 6.6 s; 29: pass, 94 states, 6.1 s
  - source-async: 27: pass, 201 states, 8.0 s; 28: pass, 201 states, 5.7 s; 29: pass, 137 states, 3.9 s
  - model-sync: 28: pass, 93 states, 6.6 s; 29: pass, 93 states, 3.5 s
  - model-async: 28: pass, 136 states, 5.1 s; 29: pass, 136 states, 4.6 s
- `stream_take1` (4)
  - source-sync: 27: pass, 379 states, 6.9 s; 28: pass, 379 states, 6.0 s; 29: pass, 351 states, 6.7 s
  - source-async: 27: pass, 2020 states, 11.0 s; 28: pass, 2020 states, 8.4 s; 29: pass, 482 states, 4.9 s
  - model-sync: 28: pass, 350 states, 5.5 s; 29: pass, 350 states, 4.3 s
  - model-async: 28: pass, 481 states, 4.9 s; 29: pass, 481 states, 4.2 s
- `suspended_halted` (4)
  - source-sync: 27: pass, 379 states, 7.2 s; 28: pass, 379 states, 5.8 s; 29: pass, 351 states, 5.5 s
  - source-async: 27: pass, 2020 states, 9.3 s; 28: pass, 2020 states, 7.4 s; 29: pass, 482 states, 4.4 s
  - model-sync: 28: unsupported; 29: unsupported
  - model-async: 28: unsupported; 29: unsupported
- `take1` (4)
  - source-sync: 27: pass, 379 states, 7.5 s; 28: pass, 379 states, 6.1 s; 29: pass, 351 states, 5.6 s
  - source-async: 27: pass, 2020 states, 9.7 s; 28: pass, 2020 states, 9.5 s; 29: pass, 482 states, 4.8 s
  - model-sync: 28: pass, 350 states, 5.6 s; 29: pass, 350 states, 3.6 s
  - model-async: 28: pass, 481 states, 7.2 s; 29: pass, 481 states, 4.0 s
- `take1_nolink` (4)
  - source-sync: 27: pass, 2188 states, 9.2 s; 28: pass, 2188 states, 8.3 s; 29: pass, 2044 states, 7.3 s
  - source-async: 27: fails NoCrash, 44687 states, 149.5 s; 28: fails NoCrash, 44687 states, 147.7 s; 29: pass, 29004 states, 40.6 s
  - model-sync: 28: pass, 2187 states, 8.2 s; 29: pass, 2043 states, 5.2 s
  - model-async: 28: fails NoCrash, 44685 states, 135.7 s; 29: pass, 29002 states, 39.7 s
- `take1_timer` (4)
  - source-sync: 27: pass, 591 states, 5.1 s; 28: pass, 591 states, 6.5 s; 29: pass, 657 states, 5.0 s
  - source-async: 27: pass, 3010 states, 8.5 s; 28: pass, 3010 states, 9.5 s; 29: pass, 848 states, 5.8 s
  - model-sync: 28: pass, 488 states, 4.7 s; 29: pass, 488 states, 4.5 s
  - model-async: 28: pass, 667 states, 5.0 s; 29: pass, 667 states, 5.0 s
- `take1_racing` (4)
  - source-sync: 27: pass, 862 states, 5.3 s; 28: pass, 862 states, 6.5 s; 29: pass, 834 states, 5.9 s
  - source-async: 27: pass, 7955 states, 19.5 s; 28: pass, 7955 states, 14.8 s; 29: pass, 1445 states, 5.6 s
  - model-sync: 28: pass, 833 states, 6.4 s; 29: pass, 833 states, 3.9 s
  - model-async: 28: pass, 1444 states, 5.6 s; 29: pass, 1444 states, 5.5 s
- `helper_killed` (5)
  - source-sync: 27: pass, 372 states, 5.3 s; 28: pass, 372 states, 6.5 s; 29: pass, 324 states, 6.1 s
  - source-async: 27: pass, 1252 states, 10.2 s; 28: pass, 1252 states, 9.8 s; 29: pass, 732 states, 5.1 s
  - model-sync: 28: pass, 322 states, 6.0 s; 29: pass, 322 states, 3.9 s
  - model-async: 28: pass, 730 states, 6.0 s; 29: pass, 730 states, 4.4 s
- `helper_killed_nolink` (5)
  - source-sync: 27: fails left/2, 619 states, 9.4 s; 28: fails left/2, 619 states, 10.4 s; 29: fails left/2, 693 states, 9.9 s
  - source-async: 27: fails left/2, 5496 states, 30.9 s; 28: fails left/2, 5496 states, 24.9 s; 29: fails left/2, 5721 states, 22.4 s
  - model-sync: 28: fails left/2, 617 states, 10.8 s; 29: fails left/2, 691 states, 7.9 s
  - model-async: 28: fails left/2, 5492 states, 23.7 s; 29: fails left/2, 5717 states, 20.6 s
- `helper_killed_sup_link` (5)
  - source-sync: 27: pass, 787 states, 6.8 s; 28: pass, 787 states, 7.9 s; 29: pass, 775 states, 6.8 s
  - source-async: 27: pass, 8596 states, 23.3 s; 28: pass, 8596 states, 17.9 s; 29: pass, 8720 states, 15.3 s
  - model-sync: 28: pass, 785 states, 7.7 s; 29: pass, 773 states, 5.1 s
  - model-async: 28: pass, 8592 states, 17.4 s; 29: pass, 8716 states, 13.8 s
- `helper_killed_timeout` (5)
  - source-sync: 27: pass, 4550 states, 11.0 s; 28: pass, 4550 states, 10.3 s; 29: pass, 4450 states, 9.4 s
  - source-async: 27: pass, 25706 states, 41.1 s; 28: pass, 25706 states, 37.8 s; 29: pass, 24934 states, 31.7 s
  - model-sync: 28: fails left/2, 1182 states, 12.7 s; 29: fails left/2, 1182 states, 8.2 s
  - model-async: 28: fails left/2, 2655 states, 14.2 s; 29: fails left/2, 2655 states, 12.0 s
- `owner_killed` (5)
  - source-sync: 27: pass, 951 states, 7.0 s; 28: pass, 951 states, 6.9 s; 29: pass, 799 states, 5.5 s
  - source-async: 27: pass, 3926 states, 10.0 s; 28: pass, 3926 states, 10.3 s; 29: pass, 1500 states, 5.2 s
  - model-sync: 28: pass, 796 states, 7.9 s; 29: pass, 796 states, 4.3 s
  - model-async: 28: pass, 1497 states, 7.4 s; 29: pass, 1497 states, 5.1 s
- `owner_killed_nolink` (5)
  - source-sync: 27: fails sup_only/1, 529 states, 10.8 s; 28: fails sup_only/1, 529 states, 9.7 s; 29: fails sup_only/1, 565 states, 8.9 s
  - source-async: 27: fails sup_only/1, 20182 states, 47.7 s; 28: fails sup_only/1, 20182 states, 54.9 s; 29: fails sup_only/1, 24946 states, 49.5 s
  - model-sync: 28: fails sup_only/1, 526 states, 9.7 s; 29: fails sup_only/1, 562 states, 6.8 s
  - model-async: 28: fails sup_only/1, 20176 states, 48.5 s; 29: fails sup_only/1, 24940 states, 48.9 s
- `owner_killed_nolink_timeout` (5)
  - source-sync: 27: fails sup_only/1, 630 states, 10.6 s; 28: fails sup_only/1, 630 states, 9.6 s; 29: fails sup_only/1, 747 states, 9.5 s
  - source-async: 27: fails sup_only/1, 26311 states, 59.5 s; 28: fails sup_only/1, 26311 states, 65.2 s; 29: fails sup_only/1, 39502 states, 76.1 s
  - model-sync: 28: fails sup_only/1, 690 states, 10.9 s; 29: fails sup_only/1, 744 states, 7.1 s
  - model-async: 28: fails sup_only/1, 29535 states, 71.9 s; 29: fails sup_only/1, 37666 states, 73.5 s
- `owner_killed_sup_link` (5)
  - source-sync: 27: pass, 569 states, 7.9 s; 28: pass, 569 states, 5.4 s; 29: pass, 601 states, 5.8 s
  - source-async: 27: pass, 38298 states, 37.7 s; 28: pass, 38298 states, 45.0 s; 29: pass, 43446 states, 38.3 s
  - model-sync: 28: pass, 566 states, 7.6 s; 29: pass, 598 states, 4.7 s
  - model-async: 28: pass, 38292 states, 41.3 s; 29: pass, 43440 states, 38.9 s
- `owner_shutdown` (5)
  - source-sync: 27: pass, 951 states, 7.9 s; 28: pass, 951 states, 5.8 s; 29: pass, 799 states, 5.9 s
  - source-async: 27: pass, 3926 states, 10.4 s; 28: pass, 3926 states, 12.0 s; 29: pass, 1500 states, 5.3 s
  - model-sync: 28: pass, 796 states, 9.0 s; 29: pass, 796 states, 4.6 s
  - model-async: 28: pass, 1497 states, 9.5 s; 29: pass, 1497 states, 5.2 s
- `suspended_owner_ends` (5)
  - source-sync: 27: fails left/2, 351 states, 10.1 s; 28: fails left/2, 351 states, 9.9 s; 29: fails left/2, 323 states, 8.5 s
  - source-async: 27: fails left/2, 2012 states, 13.7 s; 28: fails left/2, 2012 states, 16.7 s; 29: fails left/2, 466 states, 7.3 s
  - model-sync: 28: unsupported; 29: unsupported
  - model-async: 28: unsupported; 29: unsupported
- `timeout_caught_ends` (5)
  - source-sync: 27: fails left/2, 3884 states, 18.5 s; 28: fails left/2, 3884 states, 18.2 s; 29: fails left/2, 3895 states, 16.2 s
  - source-async: 27: fails left/2, 22358 states, 91.6 s; 28: fails left/2, 22358 states, 102.0 s; 29: fails left/2, 22047 states, 91.1 s
  - model-sync: 28: fails left/2, 447 states, 9.4 s; 29: fails left/2, 447 states, 6.9 s
  - model-async: 28: fails left/2, 696 states, 9.6 s; 29: fails left/2, 696 states, 7.0 s
- `hang_kill_zip` (6)
  - source-sync: 27: pass, 425 states, 6.0 s; 28: pass, 425 states, 6.0 s; 29: pass, 457 states, 5.3 s
  - source-async: 27: pass, 1759 states, 9.3 s; 28: pass, 1759 states, 7.8 s; 29: pass, 839 states, 6.7 s
  - model-sync: 28: pass, 288 states, 6.5 s; 29: pass, 288 states, 3.7 s
  - model-async: 28: pass, 389 states, 5.3 s; 29: pass, 389 states, 3.9 s
- `max_children` (6)
  - source-sync: 27: fails Deadlock, 529 states, 9.6 s; 28: fails Deadlock, 529 states, 10.1 s; 29: fails Deadlock, 465 states, 9.2 s
  - source-async: 27: fails NoCrash, 16608 states, 48.0 s; 28: fails NoCrash, 16608 states, 53.8 s; 29: fails Deadlock, 4256 states, 23.2 s
  - model-sync: 28: fails Deadlock, 528 states, 10.9 s; 29: fails Deadlock, 464 states, 6.9 s
  - model-async: 28: fails NoCrash, 16606 states, 53.1 s; 29: fails Deadlock, 4254 states, 21.1 s
- `max_children_hanging` (6)
  - source-sync: 27: pass, 241 states, 5.7 s; 28: pass, 241 states, 6.6 s; 29: pass, 195 states, 5.5 s
  - source-async: 27: pass, 1686 states, 8.2 s; 28: pass, 1686 states, 7.2 s; 29: pass, 1050 states, 8.0 s
  - model-sync: 28: pass, 240 states, 8.1 s; 29: pass, 194 states, 3.8 s
  - model-async: 28: pass, 1684 states, 8.1 s; 29: pass, 1048 states, 6.2 s
- `sup_dies` (6)
  - source-sync: 27: pass, 22716 states, 25.7 s; 28: pass, 22716 states, 24.8 s; 29: pass, 19962 states, 21.2 s
  - source-async: 28: not finished (450 s)
  - model-sync: 28: pass, 22708 states, 26.8 s
  - model-async: 28: not finished (450 s)
- `sup_dies_link` (6)
  - source-sync: 27: pass, 29158 states, 33.0 s; 28: pass, 29158 states, 30.0 s; 29: pass, 24346 states, 25.8 s
  - source-async: 28: not finished (450 s)
  - model-sync: 28: pass, 29150 states, 33.9 s
  - model-async: 28: not finished (450 s)
- `zip_crash` (6)
  - source-sync: 27: pass, 447 states, 6.5 s; 28: pass, 447 states, 5.5 s; 29: pass, 423 states, 5.6 s
  - source-async: 27: fails result_in/2, 5924 states, 22.2 s; 28: fails result_in/2, 5924 states, 25.1 s; 29: pass, 919 states, 7.7 s
  - model-sync: 28: pass, 422 states, 5.9 s; 29: pass, 422 states, 3.9 s
  - model-async: 28: pass, 918 states, 6.1 s; 29: pass, 918 states, 5.8 s
- `foreign` (7)
  - source-sync: 27: pass, 16695 states, 20.6 s; 28: pass, 16695 states, 22.7 s; 29: pass, 16299 states, 18.8 s
  - source-async: 27: not finished (450 s); 28: not finished (450 s); 29: pass, 57026 states, 77.8 s
  - model-sync: 28: pass, 16290 states, 21.3 s; 29: pass, 16290 states, 15.7 s
  - model-async: 28: pass, 57009 states, 79.4 s; 29: pass, 57009 states, 76.9 s
- `foreign_down` (7)
  - source-sync: 27: pass, 297 states, 7.0 s; 28: pass, 297 states, 7.0 s; 29: pass, 285 states, 4.9 s
  - source-async: 27: pass, 1227 states, 7.4 s; 28: pass, 1227 states, 9.5 s; 29: pass, 591 states, 6.8 s
  - model-sync: 28: pass, 282 states, 4.7 s
  - model-async: 28: pass, 587 states, 5.0 s; 29: pass, 587 states, 5.7 s
- `foreign_exit` (7)
  - source-sync: 27: pass, 297 states, 7.1 s; 28: pass, 297 states, 6.7 s; 29: pass, 285 states, 5.0 s
  - source-async: 27: pass, 1227 states, 7.7 s; 28: pass, 1227 states, 9.3 s; 29: pass, 591 states, 6.1 s
  - model-sync: 28: pass, 282 states, 4.5 s
  - model-async: 28: pass, 587 states, 5.7 s; 29: pass, 587 states, 6.6 s

## Mutants (1.20.5, sync)

Each has to be a counterexample, and is:

- `ordered3` with `unordered`: fails result_in/2, 2256 states, 12.5 s
- `ordered3` with `one_too_many`: fails at_most/3, 175 states, 18.7 s
- `four` with `one_more`: fails at_most/3, 972 states, 34.1 s
- `four_unordered` with `one_more_unordered`: fails at_most/3, 972 states, 34.4 s
- `kill_replace` with `gone_early`: fails one_task/1, 118 states, 10.3 s
- `nolink3` with `one_too_many`: fails at_most/3, 356 states, 56.9 s
- `hang_kill` with `no_timed_out`: fails result_in/2, 423 states, 12.2 s
- `race1_exit` with `no_timed_out`: fails result_in/2, 1264 states, 13.2 s
- `race1_kill` with `answer_lost`: fails result_in/2, 1295 states, 11.9 s
- `consumer_raises` with `no_close_on_raise`: fails left/2, 327 states, 9.8 s
- `input_raises` with `no_kill_on_stop`: fails left/2, 94 states, 10.1 s
- `suspended_halted` with `no_kill_on_stop`: fails left/2, 375 states, 11.1 s
- `take1` with `no_kill_on_stop`: fails left/2, 375 states, 11.9 s
- `take1_racing` with `no_cleanup`: fails no_stray_messages, 862 states, 11.5 s
- `helper_killed` with `no_link`: fails left/2, 344 states, 10.0 s
- `helper_killed` with `helper_death_lost`: fails Deadlock, 362 states, 10.2 s
- `helper_killed_timeout` with `no_enforcer`: fails left/2, 4004 states, 20.3 s
- `owner_killed` with `no_link`: fails left/2, 217 states, 11.6 s
- `hang_kill_zip` with `no_zip`: fails result_in/2, 423 states, 12.6 s
- `max_children_hanging` with `max_not_told`: fails Deadlock, 117 states, 12.0 s
- `sup_dies` with `spawn_death_lost`: fails Deadlock, 360 states, 26.3 s
- `zip_crash` with `no_zip`: fails result_in/2, 447 states, 12.8 s
- `foreign` with `any_down`: fails NoCrash, 4110 states, 13.2 s
- `foreign_down` with `any_down`: fails NoCrash, 224 states, 7.9 s
- `foreign_exit` with `any_exit`: fails Deadlock, 301 states, 7.7 s

Copies that are no mutants:

- `max_children` with `fixed_max_children`: pass, 767 states, 7.9 s
- `foreign_down` with `late_reply`: fails result_in/2 (`{:exit, :normal}`), 778 states, 9.6 s
- `race1_kill` with `late_reply`: fails result_in/2 (`{:exit, :normal}`), 3219 states, 18.3 s
- `take1_racing` with `late_reply`: fails NoCrash (`MatchError`), 2188 states, 14.3 s
