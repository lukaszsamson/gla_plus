# Messages of two senders in either order: the other campaigns again

A campaign run by choice, outside the test suite, `scripts/check.sh` and the
matrix. The BEAM keeps the order of the signals from one process to
another, and no other order. Until step 200 the model put a message of the
same node into the mailbox at the send, so no run had messages of two
senders overtake each other. `async_signals: :all` has those runs. Here the
scenarios of the campaigns that check library code from its source are run with
`true` ("async") and `:all` ("all") and compared: the verdict, and the set of
ends of all runs.

## Running it

    sh campaigns/local_order/run.sh 28 supervisor                # one campaign, all scenarios
    sh campaigns/local_order/run.sh 29 task_stream take1 four    # some of them
    MODES=all ENDS=only TLC_TIMEOUT=1800 sh campaigns/local_order/run.sh 28 task_stream ordered3
    elixir campaigns/local_order/table.exs [changed]             # the lists below
    elixir campaigns/local_order/beam/streams.exs 20             # no dependencies

Nothing is copied: the scenarios are those of the other campaigns, whose
runners take `all` as a mode (`task_stream`, `dynamic_supervisor`,
`supervisor`) or go through `campaigns/signals.ex` (`task_supervisor`,
`requests`, `registry`, `partitions`; without `SIGNALS` these scripts
check what they did before).

## Result

Scenarios on 1.20.5 / OTP 28.5.0.11 and on 1.21.0-rc.0 / OTP 29.2.1. "Not
finished" is: no result in 600 s of TLC, in one of the modes or both, so that
the two cannot be compared in full.

| campaign | pair | scenarios | same | changed | not finished |
|---|---|---|---|---|---|
| `task_stream` | 28 | 46 | 17 | 25 | 4 |
| `task_stream` | 29 | 46 | 15 | 29 | 2 |
| `task_supervisor` | 28, 29 | 7 | 6 | 1 | 0 |
| `requests` | 28, 29 | 8 | 8 | 0 | 0 |
| `dynamic_supervisor` | 28, 29 | 37 | 37 | 0 | 0 |
| `supervisor` | 28, 29 | 51 | 51 | 0 | 0 |
| `registry` | 28 | 21 | 19 | 2 | 0 |
| `registry` | 29 | 17 | 17 | 0 | 0 |
| `partitions` | 28, 29 | 7 | 7 | 0 | 0 |

- `task_stream`, not finished: `sup_dies`, `sup_dies_link` (both pairs, both modes), and on 28 `nolink3` and all ends of `take1_nolink` with `all` (both fail with `async` already, by the same `MatchError`). `race2_kill` counts as changed: `async` did not finish, but `all` has a counterexample.
- `race1_nolink` counts as changed because another law fails first; on 28 its ends are the same four, on 29 `{:exit, :normal}` is new.
- `nolink_crash` and `max_children` change on 29 and not on 28: 1.20 monitors a task late, and its `async` runs have the `{:exit, :normal}` and the `MatchError` already.
- On 29 the four scenarios of `registry` with a parallel dispatch were not run with either mode.
- No end of `async` is missing among those of `all`, wherever both sets are known.

## Findings

### 1. `Task.async_stream`: a value is lost, or the caller crashes

Every changed scenario of `task_stream` has this one cause. A task sends its
reply to the caller and ends; the stream's helper gets the `:DOWN` and
sends `{:down, _, :normal}` to the caller. The `:down` can be first. Then

- the element's result is `{:exit, :normal}`, though the task returned a value (on 1.20 also `{:exit, :noproc}`): `take1`, `race1_kill`, `foreign_down` and others. With `Enum.take(1)` that is all the caller gets;
- if the stream still waits for another task, the reply then finds no running element at its position: `MatchError` in `stream_reduce/7`, and the caller crashes: `crash_linked`, `ordered3`, `four`, `hang_kill` and others.

The smallest is `take1` (1,673 states on 29) or, for the crash, `crash_linked`
(1,167 states). The end of the trace of `crash_linked`:

    [spawned3] sends {{ref, 1}, 2} to c1, EXITS with :normal
    [spawned1] receive takes {:DOWN, _, :process, spawned3, :normal}, sends {:down, {ref, 1}, :normal} to c1
    [c1      ] a message from spawned1 arrives: {:down, {ref, 1}, :normal}
    [c1      ] a message from spawned3 arrives: {{ref, 1}, 2}
    [c1      ] EXITS with {{:badmatch, %{0 => {:running, nil}, 1 => {:done, {:exit, :normal}}}}, []}

Many of these scenarios, `ordered3`, `four` and `take1` among them, pass with
`async` on both versions: these were false passes. The behaviour itself was known
(`campaigns/task_stream/README.md`), at a few cases in 100,000s of streams
under a supervisor.
`beam/streams.exs 20`, streams / `MatchError` / `{:exit, :normal}`, in one
caller with `message_queue_data: :off_heap` to which 64 other processes send
signals:

| row | 1.20.5 / 28.5.0.11 | 1.21.0-rc.0 / 29.2.1 |
|---|---|---|
| `async_stream`, all of it | 21,020 / 73 / 12 | 33,661 / 30 / 6 |
| `async_stream_nolink`, all of it | 7,125 / 105 / 48 | 8,920 / 21 / 11 |
| `async_stream`, `take(1)` | 15,624 / 0 / 196 | 63,208 / 0 / 29 |
| `async_stream_nolink`, `take(1)` | 16,371 / 0 / 63 | 13,867 / 0 / 40 |
| `async_stream_nolink`, `timeout: 0` | 11,995 / 29 / 20 | 10,570 / 34 / 18 |

The same callers with the default mailbox: 0 odd in 122,767 and in 132,084
streams. On 1.19.7 / OTP 27 it is the same (3,277 / 113 / 18 in 10 s of the
first row).

`consumer_raises` and `consumer_raises_unordered` fail `no_stray_messages`
for the same `:down`, with the reply arriving after `stream_cleanup_inbox/2`
has looked. That late arrival is legal, and the BEAM does not have it: 0 stray
messages in all rows (see "What the BEAM does").

### 2. `Registry.dispatch/4` with `parallel: true`: no order between partitions

`dispatch_1_0_true` and `dispatch_0_1_true`: the event sent from the callback
of one partition arrives after the one sent later from the other partition's.
The two callbacks are two tasks, so nothing promises an order. The
campaign's property was too strict: it allowed `[:old]` and `[:old, :new]`,
and `[:new, :old]` belongs to them. `beam/parallel_dispatch.exs 20` (a barrier
in shared memory between the callbacks), overtaken of all: 31,747 of 99,591
(OTP 28), 33,271 of 156,155 (OTP 29); with the default mailbox 0 of 94,736 and
0 of 116,841.

### 3. The last message of a child after `Supervisor.stop/1`

`task_supervisor`, `shutdown`: a child sends `:cleaned` as it stops, the caller
stops the supervisor and looks with `after 0`: the message can still be on
its way. Child and supervisor are two senders, so a program must wait for it.
The campaign's property ("must be present") was too strict for the guarantee.
The BEAM of today keeps to it: `beam/last_words.exs 20`, rows `task`
and `plain`, `off_heap`: the message was there in all of 477,248 (OTP 28) and
881,877 (OTP 29) rounds, though in the row `order` the supervisor's `:DOWN` is
before the message in the mailbox in 33,562 of 536,996 and 3,433 of 619,578.

## What the BEAM does

A mailbox with `message_queue_data: :off_heap` gets 64 parallel buffers when
its senders contend for it, one for each hash of a sender
(`erl_proc_sig_queue.c`, read in a later checkout). The receiver empties them
one after the other, so a signal can be fetched before an earlier one of
another sender. From this follow

- the default mailbox never showed any of it, in any script here. A process with the default that relies on such an order is wrong by the documentation and works;
- a receive that looks again (`after 0`) empties the buffers again and then has what was sent before a signal that it has seen. So orders are swapped, but nothing is found missing that a later look would find;
- exit signals and `:DOWN`s go through the same buffers.

It takes many senders: with 4, as in `campaigns/task_stream/beam/`, the
overtaking was seen in some of a million rounds or never; with 64 that
send signals which leave no message (an exit signal `:normal`, a monitor taken
away) in some of a hundred or a thousand. More schedulers than cores (`--erl "+S 64:64"`)
help too: `beam/relay.exs 40` of `task_stream` had 29,040 in 1,278,492.

### A supervisor that does not know yet, with the child's `:DOWN` in hand

`max_after_down` and `look_after_end` (`dynamic_supervisor`) and `look_restarting`
(`supervisor`) fail in both modes, and those campaigns did not see it
on the BEAM: 0 in 303,000. It is there if the supervisor's mailbox is
`off_heap` (not the default; the script asks for it with `spawn_opt:`).
The child's `:EXIT` and the caller's request are from two senders.
`beam/known_dead.exs`, odd answers of all:

| row | OTP 28 | OTP 29 |
|---|---|---|
| `start_child/2` refused with `:max_children`, no child alive | 253 of 6,981 | 15,877 of 28,319 |
| `DynamicSupervisor.which_children/1` has the dead pid | 1,847 of 32,166 | 6,940 of 16,915 |
| `Supervisor.which_children/1` has the dead pid | 1,869 of 32,030 | 5,608 of 12,650 |

The default mailbox: 0 in each row. (OTP 28 and the first row of OTP 29:
20 s a row; the others 8 s.) Two of about nine runs of the script on OTP 29
stood still in the row `listed, off_heap`: six seconds after the row's end
(looked at in one of them) the supervisor was `running` in `gen_server:loop`, with the request in its
mailbox, under the flood of signals. Not looked into; never on OTP 28.

## What held

`DynamicSupervisor`, `supervisor.erl`, `PartitionSupervisor`, the Registry apart
from finding 2, and the request collections of `gen_server` have the same
verdicts and the same ends with `:all`. Their protocols do not lean on the
order of two senders beyond what `async` had shown already.

## Gaps of `:all`

None found: no message that the BEAM attributes to one sender was reordered,
so there is no `gaps/` directory here.

`:all` sometimes has fewer states than `true` (`owner_killed_sup_link`:
37,475 for 43,446 on 29, the same ends). In a scenario of three processes
whose states were dumped, the difference was messages for a dead process: with
`true` they stay on their way until they arrive, with `:all` they go with the
process. The ends were the same.

## Not covered

- `sup_dies`, `sup_dies_link`: neither mode finished, on both pairs. Tried once smaller, as 3000 random runs of depth 300 with `all` on 29: no run came to an end, so that says nothing. The same random search has the `MatchError` of finding 1 in `race2_kill` and a wrong result in `nolink3`.
- 28 with `all`: `nolink3`, and all ends of `take1_nolink`.
- All ends with `all` for most failing Task streams on 28 (the runs without laws were left out; on 29 they were made). `ordered3` finished with a limit of 1800 s: 834,115 states, 491 s, 63 ends.
- 29: parallel dispatch. 27: no check, only the Task streams on the BEAM.
- `async_signals: false`, the written model of the Task streams, the mutants, `gen_statem`, and the campaigns on external libraries.

## All scenarios

Verdict, distinct states, seconds of the whole check, number of ends, with
`async` -> `all`. The states of a failed check are where TLC stopped. One check
at a time with one TLC worker, beside other work on the machine. Where both modes pass, `:all`
has 1.15 to 1.8 times the states in the middle of a campaign and at most 2.6
times; the seconds grow by a tenth to a half, and by three quarters for
`registry` on 28.

### dynamic_supervisor, 28

- `start_vs_stop`: pass, 404, 2.9 s, 3 -> pass, 898, 3.5 s, 3
- `max_after_down`: fails result_in/3, 51, 4.4 s, 2 -> fails result_in/3, 63, 4.1 s, 2
- `start_vs_kill`: pass, 134, 2.7 s, 4 -> pass, 177, 2.7 s, 4
- `start_vs_parent_crash`: pass, 1953, 4.1 s, 3 -> pass, 3044, 5.1 s, 3
- `start_vs_parent_normal`: pass, 1049, 3.4 s, 3 -> pass, 1826, 4.0 s, 3
- `start_vs_stop_server`: pass, 304, 2.7 s, 3 -> pass, 659, 3.0 s, 3
- `stop_killed`: fails live_workers/4, 1134, 6.4 s, 4 -> fails live_workers/4, 1636, 7.2 s, 4
- `stop_noproc`: pass, 17046, 14.4 s, 1 -> pass, 28288, 25.0 s, 1
- `stop_two`: pass, 1373, 3.4 s, 1 -> pass, 2264, 4.1 s, 1
- `max_after_noproc`: fails result_in/3, 99, 4.2 s, 3 -> fails result_in/3, 121, 4.1 s, 3
- `max_racing`: pass, 98, 2.3 s, 3 -> pass, 202, 2.5 s, 3
- `max_restarting`: pass, 102, 2.3 s, 3 -> pass, 125, 2.4 s, 3
- `max_two`: pass, 55, 2.3 s, 2 -> pass, 114, 2.4 s, 2
- `max_vs_restart`: pass, 102, 2.4 s, 1 -> pass, 180, 2.5 s, 1
- `intensity`: pass, 203, 2.6 s, 1 -> pass, 300, 2.5 s, 1
- `intensity_apart`: pass, 150, 2.3 s, 1 -> pass, 163, 2.4 s, 1
- `intensity_rounded`: fails live_workers/4, 101, 4.1 s, 1 -> fails live_workers/4, 112, 4.1 s, 1
- `restarts_permanent`: pass, 1212, 2.8 s, 1 -> pass, 1420, 3.1 s, 1
- `restarts_temporary`: pass, 478, 2.5 s, 1 -> pass, 578, 2.5 s, 1
- `restarts_transient`: pass, 756, 2.6 s, 1 -> pass, 898, 2.7 s, 1
- `start_vs_give_up`: pass, 648, 2.7 s, 3 -> pass, 1396, 3.4 s, 3
- `term_report`: fails result_in/3, 625, 4.5 s, 4 -> fails result_in/3, 881, 4.9 s, 4
- `term_restarting`: pass, 104, 2.3 s, 3 -> pass, 124, 2.3 s, 3
- `term_twice`: pass, 248, 2.4 s, 2 -> pass, 461, 2.6 s, 2
- `term_unlinked`: pass, 704, 2.6 s, 1 -> pass, 1208, 3.1 s, 1
- `term_vs_crash`: pass, 612, 2.6 s, 2 -> pass, 830, 2.7 s, 2
- `term_vs_normal`: pass, 596, 2.6 s, 2 -> pass, 806, 2.8 s, 2
- `bad_starts`: pass, 3440, 4.7 s, 1 -> pass, 5628, 6.5 s, 1
- `term_brutal`: pass, 64, 2.2 s, 1 -> pass, 74, 2.2 s, 1
- `term_slow`: pass, 278, 2.3 s, 1 -> pass, 296, 2.5 s, 1
- `term_slow_two`: pass, 627, 2.6 s, 1 -> pass, 684, 2.7 s, 1
- `term_slow_two_race`: pass, 2502, 3.6 s, 1 -> pass, 2624, 3.5 s, 1
- `term_stubborn`: pass, 88, 2.1 s, 1 -> pass, 99, 2.2 s, 1
- `look_after_end`: fails result_in/3, 50, 3.8 s, 2 -> fails result_in/3, 61, 3.8 s, 2
- `look_after_noproc`: fails result_in/3, 97, 4.0 s, 3 -> fails result_in/3, 118, 4.0 s, 3
- `look_restarting`: fails result_in/3, 152, 4.0 s, 4 -> fails result_in/3, 206, 4.1 s, 4
- `look_starts`: pass, 384, 2.4 s, 6 -> pass, 1000, 2.9 s, 6

### partitions, 28

- `partition_unlocked`: fails NoCrash, 167, 6.4 s, 2 -> fails NoCrash, 254, 6.8 s, 2
- `partition_routing`: pass, 1031, 3.5 s, 1 -> pass, 1276, 3.7 s, 1
- `partition_grow`: pass, 3367, 7.1 s, 2 -> pass, 2163, 5.6 s, 2
- `partition_compete`: pass, 13994, 19.5 s, 2 -> pass, 8015, 13.2 s, 2
- `partition_drain`: pass, 3781, 7.6 s, 2 -> pass, 2305, 6.0 s, 2
- `partition_replace`: pass, 148, 2.8 s, 1 -> pass, 221, 2.9 s, 1
- `partition_via`: pass, 15163, 32.0 s, 1 -> pass, 17369, 37.3 s, 1

### registry, 28

- `registry_dispatch`: pass, 280, 3.8 s, 2 -> pass, 415, 4.2 s, 2
- `registry_fresh`: fails fresh/1, 280, 7.1 s, 2 -> fails fresh/1, 415, 7.7 s, 2
- `registry_duplicates`: pass, 7063, 9.1 s, 1 -> pass, 10661, 12.4 s, 1
- `registry_reclaim`: pass, 287, 3.8 s, 1 -> pass, 297, 3.8 s, 1
- `registry_replace`: pass, 422, 4.1 s, 1 -> pass, 519, 4.3 s, 1
- `dispatch_1_0_false`: pass, 1712, 4.3 s, 1 -> pass, 2063, 4.6 s, 1
- `dispatch_snapshot`: fails seen/2, 1712, 8.1 s, 1 -> fails seen/2, 2063, 9.0 s, 1
- `dispatch_1_1_false`: pass, 1588, 4.1 s, 1 -> pass, 1903, 4.7 s, 1
- `dispatch_0_0_false`: pass, 1508, 4.5 s, 1 -> pass, 1823, 4.5 s, 1
- `dispatch_0_1_false`: pass, 1458, 4.1 s, 1 -> pass, 1773, 4.4 s, 1
- `dispatch_1_0_true`: pass, 160125, 144.9 s, 2 -> fails allowed/2, 325073, 664.9 s, 3 (**verdict**)
- `registry_restart_unique`: pass, 371, 3.2 s, 1 -> pass, 394, 3.1 s, 1
- `registry_restart_duplicate`: pass, 97, 2.9 s, 1 -> pass, 104, 2.9 s, 1
- `registry_lock_false`: pass, 697, 3.4 s, 1 -> pass, 910, 3.8 s, 1
- `registry_lock_active_false`: pass, 1208, 4.9 s, 1 -> pass, 1711, 5.4 s, 1
- `registry_lock_true`: fails exclusive/1, 453, 6.0 s, 1 -> fails exclusive/1, 425, 6.4 s, 1
- `registry_lock_active_true`: fails exclusive_execution/2, 310, 7.2 s, 1 -> fails exclusive_execution/2, 274, 7.4 s, 1
- `registry_handoff`: pass, 748, 3.7 s, 1 -> pass, 855, 3.7 s, 1
- `dispatch_1_1_true`: pass, 112496, 89.8 s, 1 -> pass, 186877, 170.9 s, 1
- `dispatch_0_0_true`: pass, 99310, 77.4 s, 1 -> pass, 165815, 153.2 s, 1
- `dispatch_0_1_true`: pass, 147143, 114.0 s, 2 -> fails allowed/2, 301287, 527.9 s, 3 (**verdict**)

### requests, 28

- `requests_wait`: pass, 62, 1.6 s, 1 -> pass, 84, 1.6 s, 1
- `requests_abandon`: pass, 88, 1.6 s, 1 -> pass, 109, 1.6 s, 1
- `requests_check`: pass, 48, 1.6 s, 1 -> pass, 68, 1.6 s, 1
- `requests_down`: pass, 60, 1.6 s, 1 -> pass, 76, 1.6 s, 1
- `requests_leak`: fails no_stray_messages, 64, 2.8 s, 1 -> fails no_stray_messages, 86, 2.9 s, 1
- `requests_missing`: pass, 49, 1.6 s, 1 -> pass, 62, 1.6 s, 1
- `requests_partial`: pass, 65, 1.6 s, 1 -> pass, 81, 1.7 s, 1
- `requests_race`: pass, 206, 1.7 s, 2 -> pass, 358, 1.8 s, 2

### supervisor, 28

- `crashes_apart`: pass, 184, 2.3 s, 1 -> pass, 212, 2.3 s, 1
- `crashes_rounded`: fails result_in/3, 117, 4.0 s, 2 -> fails result_in/3, 130, 4.0 s, 2
- `eventually_gives_up`: pass, 55, 2.3 s, 1 -> pass, 80, 2.4 s, 1
- `exceeded_all`: pass, 764, 2.6 s, 2 -> pass, 938, 2.8 s, 2
- `exceeded_one`: pass, 576, 2.6 s, 2 -> pass, 710, 2.7 s, 2
- `exceeded_rest`: pass, 1576, 3.3 s, 2 -> pass, 1942, 3.7 s, 2
- `failed_starts_count`: pass, 129, 2.3 s, 1 -> pass, 168, 2.3 s, 1
- `failed_starts_exceed`: pass, 358, 2.4 s, 2 -> pass, 470, 2.5 s, 2
- `leads_to_restart`: pass, 57, 2.3 s, 1 -> pass, 82, 2.5 s, 1
- `within_all`: pass, 315, 2.4 s, 1 -> pass, 400, 2.6 s, 1
- `within_one`: pass, 167, 2.3 s, 1 -> pass, 212, 2.4 s, 1
- `within_rest`: pass, 617, 2.8 s, 1 -> pass, 784, 3.0 s, 1
- `parent_ends`: pass, 86, 2.2 s, 1 -> pass, 90, 2.3 s, 1
- `start_fails`: pass, 43, 2.2 s, 1 -> pass, 43, 2.3 s, 1
- `stop_infinity`: pass, 1802, 3.3 s, 1 -> pass, 2528, 4.1 s, 1
- `stop_killed`: pass, 3014, 4.3 s, 4 -> pass, 3860, 5.2 s, 4
- `stop_order`: pass, 562, 2.7 s, 1 -> pass, 884, 2.9 s, 1
- `stop_slow`: pass, 7861, 7.5 s, 1 -> pass, 9967, 9.3 s, 1
- `stop_stubborn`: pass, 372, 2.5 s, 1 -> pass, 562, 2.6 s, 1
- `stop_vs_exit`: pass, 9571, 8.4 s, 3 -> pass, 18636, 17.3 s, 3
- `all_death_while_restarting`: pass, 25897, 33.7 s, 3 -> pass, 41436, 58.6 s, 3
- `all_order`: pass, 765, 3.2 s, 1 -> pass, 972, 3.4 s, 1
- `all_two_deaths`: pass, 557, 2.7 s, 1 -> pass, 674, 3.0 s, 1
- `rest_death_while_restarting`: pass, 4080, 6.6 s, 3 -> pass, 5941, 9.0 s, 3
- `rest_order`: pass, 765, 3.2 s, 1 -> pass, 972, 3.5 s, 1
- `rest_two_deaths`: fails result_in/3, 432, 4.8 s, 2 -> fails result_in/3, 545, 4.8 s, 2
- `rest_two_deaths_enough`: pass, 447, 2.6 s, 2 -> pass, 560, 2.8 s, 2
- `all_in_turn`: pass, 444, 2.5 s, 1 -> pass, 517, 2.5 s, 1
- `all_while_pending`: fails result_in/3, 575, 4.8 s, 2 -> fails result_in/3, 858, 5.6 s, 2
- `all_while_restarting`: pass, 191, 2.3 s, 1 -> pass, 296, 2.3 s, 1
- `any_insignificant`: pass, 99, 2.1 s, 1 -> pass, 116, 2.2 s, 1
- `any_normal`: pass, 196, 2.3 s, 1 -> pass, 213, 2.2 s, 1
- `any_temporary_crash`: pass, 196, 2.2 s, 1 -> pass, 213, 2.2 s, 1
- `any_terminated`: pass, 69, 2.1 s, 1 -> pass, 84, 2.2 s, 1
- `any_transient_crash`: pass, 129, 2.2 s, 1 -> pass, 146, 2.2 s, 1
- `any_vs_all_restart`: pass, 518, 2.4 s, 2 -> pass, 639, 2.4 s, 2
- `delete_pending`: fails result_in/3, 325, 4.1 s, 2 -> fails result_in/3, 413, 4.3 s, 2
- `delete_vs_crash`: pass, 107, 2.1 s, 2 -> pass, 136, 2.2 s, 2
- `delete_vs_restart`: pass, 109, 2.1 s, 2 -> pass, 176, 2.2 s, 2
- `restart_pending`: fails result_in/3, 380, 4.3 s, 2 -> fails result_in/3, 493, 4.7 s, 2
- `restart_twice`: pass, 125, 2.2 s, 2 -> pass, 215, 2.3 s, 2
- `restart_vs_crash`: pass, 107, 2.3 s, 2 -> pass, 136, 2.3 s, 2
- `start_vs_crash`: pass, 109, 2.3 s, 2 -> pass, 140, 2.3 s, 2
- `term_sibling_crash`: pass, 727, 3.0 s, 2 -> pass, 1124, 3.3 s, 2
- `term_strands_all`: fails runs/2, 280, 4.3 s, 3 -> fails runs/2, 339, 4.4 s, 3
- `term_strands_rest`: fails runs/2, 280, 4.4 s, 3 -> fails runs/2, 339, 4.5 s, 3
- `term_vs_crash`: pass, 362, 2.6 s, 2 -> pass, 512, 2.7 s, 2
- `term_vs_failing`: pass, 138, 2.3 s, 2 -> pass, 163, 2.4 s, 2
- `look_noproc`: fails result_in/3, 148, 4.0 s, 5 -> fails result_in/3, 197, 4.1 s, 5
- `look_pending`: fails result_in/3, 423, 4.4 s, 3 -> fails result_in/3, 591, 4.8 s, 3
- `look_restarting`: fails result_in/3, 368, 4.4 s, 4 -> fails result_in/3, 513, 4.6 s, 4

### task_stream, 28

- `crash_linked`: pass, 2725, 4.5 s, 1 -> fails NoCrash, 4907, 11.9 s, ? (**verdict**)
- `crash_trapping`: fails result_in/3, 5924, 11.9 s, 2 -> fails NoCrash, 7201, 14.2 s, ? (**verdict**)
- `nolink_crash`: fails NoCrash, 32154, 55.7 s, 8 -> fails NoCrash, 64217, 125.6 s, 8
- `ordered3`: pass, 38705, 39.9 s, 1 -> fails NoCrash, 35182, 65.0 s, 63 (**verdict**)
- `unordered3`: pass, 39569, 40.6 s, 4 -> fails NoCrash, 35182, 63.4 s, ? (**verdict**)
- `four`: pass, 133553, 134.0 s, 1 -> fails NoCrash, 35182, 59.5 s, ? (**verdict**)
- `four_unordered`: pass, 169857, 164.0 s, 8 -> fails NoCrash, 35182, 59.7 s, ? (**verdict**)
- `kill_replace`: pass, 1309, 3.4 s, 1 -> pass, 2548, 4.4 s, 1
- `nolink3`: fails NoCrash, 286027, 567.2 s, ? -> not finished, 600.6 s, ? (**verdict**)
- `hang_exit`: pass, 1608, 3.3 s, 1 -> fails NoCrash, 3343, 9.3 s, ? (**verdict**)
- `hang_kill`: pass, 1759, 3.4 s, 1 -> fails NoCrash, 3343, 9.2 s, ? (**verdict**)
- `race1_exit`: pass, 3946, 4.3 s, 2 -> fails result_in/3, 7813, 14.3 s, 4 (**verdict**)
- `race1_kill`: pass, 4097, 4.4 s, 2 -> fails result_in/3, 7932, 15.6 s, 4 (**verdict**)
- `race1_nolink`: fails no_stray_messages, 37973, 56.5 s, 4 -> fails result_in/3, 83918, 141.9 s, 4 (**verdict**)
- `race2_kill`: not finished, 600.7 s, ? -> fails NoCrash, 71658, 89.4 s, ? (**verdict**)
- `timeout_caught_left`: fails live_workers/4, 38924, 43.2 s, 1 -> fails live_workers/4, 110842, 151.6 s, 1
- `timeout_caught_mail`: fails no_stray_messages, 38924, 44.4 s, 1 -> fails no_stray_messages, 110842, 153.0 s, 1
- `consumer_raises`: pass, 2020, 3.9 s, 1 -> fails no_stray_messages, 7182, 15.1 s, 1 (**verdict**)
- `consumer_raises_unordered`: pass, 2020, 4.0 s, 1 -> fails no_stray_messages, 7186, 15.2 s, 1 (**verdict**)
- `input_raises`: pass, 201, 2.9 s, 1 -> pass, 323, 3.0 s, 1
- `stream_take1`: pass, 2020, 4.2 s, 1 -> fails result_in/3, 7598, 15.9 s, 3 (**verdict**)
- `suspended_halted`: pass, 2020, 3.9 s, 1 -> fails result_in/3, 7598, 15.4 s, 3 (**verdict**)
- `take1`: pass, 2020, 4.1 s, 1 -> fails result_in/3, 7598, 15.7 s, 3 (**verdict**)
- `take1_nolink`: fails NoCrash, 44687, 73.1 s, 7 -> fails NoCrash, 83613, 148.4 s, ? (**ends unknown**)
- `take1_racing`: pass, 7955, 6.8 s, 1 -> fails NoCrash, 9295, 16.6 s, ? (**verdict**)
- `take1_timer`: pass, 3010, 4.4 s, 1 -> fails result_in/3, 12546, 21.7 s, 3 (**verdict**)
- `helper_killed`: pass, 1252, 3.5 s, 1 -> pass, 1996, 4.0 s, 1
- `helper_killed_nolink`: fails live_workers/4, 5496, 12.9 s, 2 -> fails live_workers/4, 8636, 18.3 s, 2
- `helper_killed_sup_link`: pass, 8596, 8.4 s, 1 -> pass, 12014, 11.6 s, 1
- `helper_killed_timeout`: pass, 25706, 17.0 s, 2 -> pass, 47140, 33.1 s, 2
- `owner_killed`: pass, 3926, 4.9 s, 1 -> pass, 7978, 8.2 s, 1
- `owner_killed_nolink`: fails sup_only/1, 20182, 27.3 s, 3 -> fails sup_only/1, 18399, 26.3 s, 3
- `owner_killed_nolink_timeout`: fails sup_only/1, 26311, 33.6 s, 3 -> fails sup_only/1, 25039, 33.0 s, 3
- `owner_killed_sup_link`: pass, 38298, 22.3 s, 2 -> pass, 33275, 20.9 s, 2
- `owner_shutdown`: pass, 3926, 6.0 s, 1 -> pass, 7978, 10.2 s, 1
- `suspended_owner_ends`: fails live_workers/4, 2012, 7.4 s, 1 -> fails result_in/3, 6807, 14.1 s, 3 (**verdict**)
- `timeout_caught_ends`: fails live_workers/4, 22358, 46.0 s, 2 -> fails live_workers/4, 60224, 146.0 s, 2
- `hang_kill_zip`: pass, 1759, 3.6 s, 1 -> fails NoCrash, 3343, 9.9 s, ? (**verdict**)
- `max_children`: fails NoCrash, 16608, 25.0 s, 16 -> fails NoCrash, 31804, 51.0 s, 16
- `max_children_hanging`: pass, 1686, 3.7 s, 1 -> pass, 3163, 4.8 s, 1
- `sup_dies`: not finished, 600.7 s, ? -> not finished, 600.6 s, ? (**ends unknown**)
- `sup_dies_link`: not finished, 600.7 s, ? -> not finished, 600.6 s, ? (**ends unknown**)
- `zip_crash`: fails result_in/3, 5924, 11.1 s, 2 -> fails NoCrash, 7201, 13.4 s, ? (**verdict**)
- `foreign`: pass, 400825, 242.2 s, 1 -> fails NoCrash, 174458, 243.9 s, ? (**verdict**)
- `foreign_down`: pass, 1227, 3.2 s, 1 -> fails result_in/3, 2869, 7.6 s, 3 (**verdict**)
- `foreign_exit`: pass, 1227, 3.1 s, 1 -> fails result_in/3, 2869, 7.5 s, 3 (**verdict**)

### task_supervisor, 28

- `supervised_tasks_race`: pass, 6103, 5.0 s, 2 -> pass, 12920, 9.4 s, 2
- `supervised_tasks_cancel`: pass, 747, 2.5 s, 1 -> pass, 1209, 2.8 s, 1
- `supervised_tasks_returned`: pass, 646, 2.4 s, 1 -> pass, 1046, 2.6 s, 1
- `supervised_tasks_linked`: fails Deadlock, 600, 4.5 s, 1 -> fails Deadlock, 745, 4.7 s, 1
- `supervised_tasks_independent`: pass, 462, 2.4 s, 1 -> pass, 651, 2.4 s, 1
- `supervised_tasks_shutdown`: pass, 165, 2.2 s, 1 -> fails result_in/3, 356, 4.3 s, 2 (**verdict**)
- `supervised_tasks_brutal`: fails result_in/3, 148, 4.1 s, 1 -> fails result_in/3, 238, 4.2 s, 1

### dynamic_supervisor, 29

- `start_vs_kill`: pass, 134, 2.0 s, 4 -> pass, 177, 2.1 s, 4
- `start_vs_parent_crash`: pass, 1639, 3.0 s, 3 -> pass, 2545, 3.7 s, 3
- `start_vs_parent_normal`: pass, 952, 2.6 s, 3 -> pass, 1646, 3.2 s, 3
- `start_vs_stop`: pass, 326, 2.4 s, 3 -> pass, 703, 2.6 s, 3
- `start_vs_stop_server`: pass, 280, 2.2 s, 3 -> pass, 599, 2.4 s, 3
- `stop_killed`: pass, 1187, 2.7 s, 3 -> pass, 1634, 3.0 s, 3
- `stop_noproc`: fails Deadlock, 17326, 25.5 s, 1 -> fails Deadlock, 28807, 45.9 s, 1
- `stop_two`: pass, 1245, 2.8 s, 1 -> pass, 2048, 3.5 s, 1
- `max_after_down`: fails result_in/3, 51, 3.2 s, 2 -> fails result_in/3, 63, 3.4 s, 2
- `max_after_noproc`: fails result_in/3, 99, 3.4 s, 3 -> fails result_in/3, 121, 3.5 s, 3
- `max_racing`: pass, 98, 2.0 s, 3 -> pass, 202, 2.1 s, 3
- `max_restarting`: pass, 102, 1.9 s, 3 -> pass, 125, 1.9 s, 3
- `max_two`: pass, 55, 1.9 s, 2 -> pass, 114, 2.0 s, 2
- `max_vs_restart`: pass, 102, 2.1 s, 1 -> pass, 180, 2.1 s, 1
- `intensity`: pass, 157, 2.0 s, 1 -> pass, 231, 2.1 s, 1
- `intensity_apart`: pass, 150, 1.9 s, 1 -> pass, 163, 1.9 s, 1
- `intensity_rounded`: fails live_workers/4, 101, 3.4 s, 1 -> fails live_workers/4, 112, 3.5 s, 1
- `restarts_permanent`: pass, 1066, 2.4 s, 1 -> pass, 1274, 2.5 s, 1
- `restarts_temporary`: pass, 478, 2.2 s, 1 -> pass, 578, 2.2 s, 1
- `restarts_transient`: pass, 700, 2.2 s, 1 -> pass, 842, 2.3 s, 1
- `start_vs_give_up`: pass, 464, 2.3 s, 3 -> pass, 982, 2.7 s, 3
- `term_report`: pass, 350, 2.1 s, 3 -> pass, 518, 2.2 s, 3
- `term_restarting`: pass, 106, 1.9 s, 3 -> pass, 126, 2.0 s, 3
- `term_twice`: pass, 199, 2.0 s, 2 -> pass, 360, 2.3 s, 2
- `term_unlinked`: pass, 437, 2.3 s, 1 -> pass, 763, 2.4 s, 1
- `term_vs_crash`: pass, 346, 2.2 s, 2 -> pass, 496, 2.3 s, 2
- `term_vs_normal`: pass, 330, 2.2 s, 2 -> pass, 472, 2.3 s, 2
- `bad_starts`: pass, 3440, 4.1 s, 1 -> pass, 5628, 5.8 s, 1
- `term_brutal`: pass, 41, 1.9 s, 1 -> pass, 51, 1.8 s, 1
- `term_slow`: pass, 331, 2.1 s, 1 -> pass, 349, 2.1 s, 1
- `term_slow_two`: pass, 618, 2.3 s, 1 -> pass, 675, 2.3 s, 1
- `term_slow_two_race`: pass, 2844, 3.3 s, 1 -> pass, 2966, 3.4 s, 1
- `term_stubborn`: pass, 70, 1.8 s, 1 -> pass, 81, 1.8 s, 1
- `look_after_end`: fails result_in/3, 50, 3.3 s, 2 -> fails result_in/3, 61, 3.3 s, 2
- `look_after_noproc`: fails result_in/3, 97, 3.4 s, 3 -> fails result_in/3, 118, 3.5 s, 3
- `look_restarting`: fails result_in/3, 152, 3.5 s, 4 -> fails result_in/3, 206, 3.7 s, 4
- `look_starts`: pass, 384, 2.1 s, 6 -> pass, 1000, 2.6 s, 6

### partitions, 29

- `partition_unlocked`: fails NoCrash, 167, 7.5 s, 2 -> fails NoCrash, 254, 7.9 s, 2
- `partition_routing`: pass, 1031, 3.5 s, 1 -> pass, 1276, 3.8 s, 1
- `partition_grow`: pass, 3367, 7.6 s, 2 -> pass, 2163, 6.5 s, 2
- `partition_compete`: pass, 13994, 21.7 s, 2 -> pass, 8015, 15.1 s, 2
- `partition_drain`: pass, 3781, 8.5 s, 2 -> pass, 2305, 6.7 s, 2
- `partition_replace`: pass, 148, 3.5 s, 1 -> pass, 221, 3.4 s, 1
- `partition_via`: pass, 15163, 37.5 s, 1 -> pass, 17369, 42.5 s, 1

### registry, 29

- `registry_dispatch`: pass, 280, 5.3 s, 2 -> pass, 415, 5.3 s, 2
- `registry_fresh`: fails fresh/1, 280, 9.3 s, 2 -> fails fresh/1, 415, 10.0 s, 2
- `registry_duplicates`: pass, 7063, 11.1 s, 1 -> pass, 10661, 14.5 s, 1
- `registry_reclaim`: pass, 287, 5.0 s, 1 -> pass, 297, 5.1 s, 1
- `registry_replace`: pass, 422, 4.8 s, 1 -> pass, 519, 4.8 s, 1
- `dispatch_1_0_false`: pass, 1712, 5.1 s, 1 -> pass, 2063, 5.6 s, 1
- `dispatch_snapshot`: fails seen/2, 1712, 10.0 s, 1 -> fails seen/2, 2063, 10.2 s, 1
- `dispatch_1_1_false`: pass, 1588, 4.7 s, 1 -> pass, 1903, 5.2 s, 1
- `dispatch_0_0_false`: pass, 1508, 4.8 s, 1 -> pass, 1823, 4.8 s, 1
- `dispatch_0_1_false`: pass, 1458, 4.7 s, 1 -> pass, 1773, 5.2 s, 1
- `registry_restart_unique`: pass, 371, 3.4 s, 1 -> pass, 394, 3.4 s, 1
- `registry_restart_duplicate`: pass, 97, 3.1 s, 1 -> pass, 104, 3.1 s, 1
- `registry_lock_false`: pass, 697, 3.9 s, 1 -> pass, 910, 4.1 s, 1
- `registry_lock_active_false`: pass, 1208, 5.2 s, 1 -> pass, 1711, 5.8 s, 1
- `registry_lock_true`: fails exclusive/1, 453, 6.3 s, 1 -> fails exclusive/1, 425, 6.3 s, 1
- `registry_lock_active_true`: fails exclusive_execution/2, 310, 7.3 s, 1 -> fails exclusive_execution/2, 274, 7.2 s, 1
- `registry_handoff`: pass, 748, 3.7 s, 1 -> pass, 855, 4.1 s, 1

### requests, 29

- `requests_wait`: pass, 62, 1.6 s, 1 -> pass, 84, 1.7 s, 1
- `requests_abandon`: pass, 88, 1.6 s, 1 -> pass, 109, 1.6 s, 1
- `requests_check`: pass, 48, 1.6 s, 1 -> pass, 68, 1.6 s, 1
- `requests_down`: pass, 60, 1.6 s, 1 -> pass, 76, 1.6 s, 1
- `requests_leak`: fails no_stray_messages, 64, 2.9 s, 1 -> fails no_stray_messages, 86, 2.9 s, 1
- `requests_missing`: pass, 49, 1.6 s, 1 -> pass, 62, 1.6 s, 1
- `requests_partial`: pass, 65, 1.6 s, 1 -> pass, 81, 1.6 s, 1
- `requests_race`: pass, 206, 1.7 s, 2 -> pass, 358, 1.8 s, 2

### supervisor, 29

- `crashes_apart`: pass, 184, 2.3 s, 1 -> pass, 212, 2.3 s, 1
- `crashes_rounded`: fails result_in/3, 117, 4.0 s, 2 -> fails result_in/3, 130, 4.1 s, 2
- `eventually_gives_up`: pass, 55, 2.3 s, 1 -> pass, 80, 2.5 s, 1
- `exceeded_all`: pass, 764, 2.6 s, 2 -> pass, 938, 2.9 s, 2
- `exceeded_one`: pass, 576, 2.5 s, 2 -> pass, 710, 2.7 s, 2
- `exceeded_rest`: pass, 1576, 3.3 s, 2 -> pass, 1942, 3.6 s, 2
- `failed_starts_count`: pass, 129, 2.3 s, 1 -> pass, 168, 2.3 s, 1
- `failed_starts_exceed`: pass, 358, 2.4 s, 2 -> pass, 470, 2.5 s, 2
- `leads_to_restart`: pass, 57, 2.4 s, 1 -> pass, 82, 2.6 s, 1
- `within_all`: pass, 315, 2.4 s, 1 -> pass, 400, 2.4 s, 1
- `within_one`: pass, 167, 2.3 s, 1 -> pass, 212, 2.3 s, 1
- `within_rest`: pass, 617, 2.8 s, 1 -> pass, 784, 3.0 s, 1
- `parent_ends`: pass, 86, 2.4 s, 1 -> pass, 90, 2.3 s, 1
- `start_fails`: pass, 43, 2.2 s, 1 -> pass, 43, 2.1 s, 1
- `stop_infinity`: pass, 1802, 3.3 s, 1 -> pass, 2528, 3.9 s, 1
- `stop_killed`: pass, 3014, 4.2 s, 4 -> pass, 3860, 4.9 s, 4
- `stop_order`: pass, 562, 2.5 s, 1 -> pass, 884, 2.9 s, 1
- `stop_slow`: pass, 7861, 7.0 s, 1 -> pass, 9967, 9.2 s, 1
- `stop_stubborn`: pass, 372, 2.5 s, 1 -> pass, 562, 2.7 s, 1
- `stop_vs_exit`: pass, 9571, 8.3 s, 3 -> pass, 18636, 16.7 s, 3
- `all_death_while_restarting`: pass, 25897, 33.0 s, 3 -> pass, 41436, 60.2 s, 3
- `all_order`: pass, 765, 3.4 s, 1 -> pass, 972, 3.5 s, 1
- `all_two_deaths`: pass, 557, 2.8 s, 1 -> pass, 674, 3.0 s, 1
- `rest_death_while_restarting`: pass, 4080, 7.1 s, 3 -> pass, 5941, 9.8 s, 3
- `rest_order`: pass, 765, 3.5 s, 1 -> pass, 972, 3.8 s, 1
- `rest_two_deaths`: fails result_in/3, 432, 5.1 s, 2 -> fails result_in/3, 545, 5.3 s, 2
- `rest_two_deaths_enough`: pass, 447, 2.9 s, 2 -> pass, 560, 3.0 s, 2
- `all_in_turn`: pass, 444, 2.6 s, 1 -> pass, 517, 2.8 s, 1
- `all_while_pending`: fails result_in/3, 575, 5.8 s, 2 -> fails result_in/3, 858, 5.9 s, 2
- `all_while_restarting`: pass, 191, 2.4 s, 1 -> pass, 296, 2.4 s, 1
- `any_insignificant`: pass, 99, 2.3 s, 1 -> pass, 116, 2.5 s, 1
- `any_normal`: pass, 196, 2.4 s, 1 -> pass, 213, 2.4 s, 1
- `any_temporary_crash`: pass, 196, 2.4 s, 1 -> pass, 213, 2.4 s, 1
- `any_terminated`: pass, 69, 2.4 s, 1 -> pass, 84, 2.5 s, 1
- `any_transient_crash`: pass, 129, 2.3 s, 1 -> pass, 146, 2.4 s, 1
- `any_vs_all_restart`: pass, 518, 2.7 s, 2 -> pass, 639, 2.7 s, 2
- `delete_pending`: fails result_in/3, 325, 4.7 s, 2 -> fails result_in/3, 413, 5.1 s, 2
- `delete_vs_crash`: pass, 107, 2.4 s, 2 -> pass, 136, 2.4 s, 2
- `delete_vs_restart`: pass, 109, 2.4 s, 2 -> pass, 176, 2.5 s, 2
- `restart_pending`: fails result_in/3, 380, 4.7 s, 2 -> fails result_in/3, 493, 5.0 s, 2
- `restart_twice`: pass, 125, 2.4 s, 2 -> pass, 215, 2.5 s, 2
- `restart_vs_crash`: pass, 107, 2.4 s, 2 -> pass, 136, 2.5 s, 2
- `start_vs_crash`: pass, 109, 2.4 s, 2 -> pass, 140, 2.5 s, 2
- `term_sibling_crash`: pass, 727, 3.1 s, 2 -> pass, 1124, 3.6 s, 2
- `term_strands_all`: fails runs/2, 280, 4.6 s, 3 -> fails runs/2, 339, 4.8 s, 3
- `term_strands_rest`: fails runs/2, 280, 4.7 s, 3 -> fails runs/2, 339, 4.9 s, 3
- `term_vs_crash`: pass, 362, 2.6 s, 2 -> pass, 512, 2.8 s, 2
- `term_vs_failing`: pass, 138, 2.4 s, 2 -> pass, 163, 2.4 s, 2
- `look_noproc`: fails result_in/3, 148, 4.2 s, 5 -> fails result_in/3, 197, 4.4 s, 5
- `look_pending`: fails result_in/3, 423, 4.9 s, 3 -> fails result_in/3, 591, 5.1 s, 3
- `look_restarting`: fails result_in/3, 368, 4.7 s, 4 -> fails result_in/3, 513, 5.0 s, 4

### task_stream, 29

- `crash_linked`: pass, 565, 3.5 s, 1 -> fails NoCrash, 1167, 7.1 s, 2 (**verdict**)
- `crash_trapping`: pass, 919, 3.5 s, 1 -> fails NoCrash, 1515, 7.6 s, 3 (**verdict**)
- `nolink_crash`: pass, 16404, 16.9 s, 1 -> fails NoCrash, 15435, 33.7 s, 3 (**verdict**)
- `ordered3`: pass, 3584, 6.8 s, 1 -> fails NoCrash, 5473, 15.3 s, 28 (**verdict**)
- `unordered3`: pass, 3681, 6.4 s, 4 -> fails NoCrash, 5473, 14.3 s, 39 (**verdict**)
- `four`: pass, 7228, 9.6 s, 1 -> fails NoCrash, 5473, 13.8 s, 76 (**verdict**)
- `four_unordered`: pass, 8725, 10.6 s, 8 -> fails NoCrash, 5473, 13.6 s, 118 (**verdict**)
- `kill_replace`: pass, 1025, 3.3 s, 1 -> pass, 2018, 4.1 s, 1
- `nolink3`: pass, 90488, 103.4 s, 1 -> fails NoCrash, 160925, 344.4 s, ? (**verdict**)
- `hang_exit`: pass, 688, 3.0 s, 1 -> fails NoCrash, 1063, 6.4 s, 2 (**verdict**)
- `hang_kill`: pass, 839, 3.0 s, 1 -> fails NoCrash, 1063, 6.5 s, 2 (**verdict**)
- `race1_exit`: pass, 3707, 4.4 s, 2 -> fails result_in/3, 6668, 13.8 s, 3 (**verdict**)
- `race1_kill`: pass, 3858, 4.5 s, 2 -> fails result_in/3, 6787, 15.5 s, 3 (**verdict**)
- `race1_nolink`: fails no_stray_messages, 78519, 90.9 s, 3 -> fails result_in/3, 125697, 227.7 s, 4 (**verdict**)
- `race2_kill`: not finished, 600.9 s, ? -> fails NoCrash, 54327, 70.0 s, ? (**verdict**)
- `timeout_caught_left`: fails live_workers/4, 38613, 42.9 s, 1 -> fails live_workers/4, 110143, 148.8 s, 1
- `timeout_caught_mail`: fails no_stray_messages, 38613, 44.4 s, 1 -> fails no_stray_messages, 110143, 148.7 s, 1
- `consumer_raises`: pass, 482, 2.8 s, 1 -> fails no_stray_messages, 1671, 6.8 s, 1 (**verdict**)
- `consumer_raises_unordered`: pass, 482, 3.0 s, 1 -> fails no_stray_messages, 1673, 6.8 s, 1 (**verdict**)
- `input_raises`: pass, 137, 2.6 s, 1 -> pass, 223, 2.7 s, 1
- `stream_take1`: pass, 482, 3.0 s, 1 -> fails result_in/3, 1673, 7.3 s, 2 (**verdict**)
- `suspended_halted`: pass, 482, 2.8 s, 1 -> fails result_in/3, 1673, 6.8 s, 2 (**verdict**)
- `take1`: pass, 482, 2.9 s, 1 -> fails result_in/3, 1673, 7.1 s, 2 (**verdict**)
- `take1_nolink`: pass, 29004, 22.9 s, 1 -> fails NoCrash, 27295, 51.6 s, 4 (**verdict**)
- `take1_racing`: pass, 1445, 3.5 s, 1 -> fails NoCrash, 2114, 7.7 s, 4 (**verdict**)
- `take1_timer`: pass, 848, 3.2 s, 1 -> fails result_in/3, 3235, 9.4 s, 2 (**verdict**)
- `helper_killed`: pass, 732, 3.2 s, 1 -> pass, 1276, 3.6 s, 1
- `helper_killed_nolink`: fails live_workers/4, 5721, 13.1 s, 2 -> fails live_workers/4, 8253, 17.7 s, 2
- `helper_killed_sup_link`: pass, 8720, 8.7 s, 1 -> pass, 11458, 11.3 s, 1
- `helper_killed_timeout`: pass, 24934, 17.1 s, 2 -> pass, 41012, 29.1 s, 2
- `owner_killed`: pass, 1500, 3.5 s, 1 -> pass, 2800, 4.5 s, 1
- `owner_killed_nolink`: fails sup_only/1, 24946, 31.6 s, 3 -> fails sup_only/1, 21447, 29.1 s, 3
- `owner_killed_nolink_timeout`: fails sup_only/1, 39502, 48.4 s, 3 -> fails sup_only/1, 31586, 41.3 s, 3
- `owner_killed_sup_link`: pass, 43446, 25.4 s, 2 -> pass, 37475, 23.0 s, 2
- `owner_shutdown`: pass, 1500, 3.6 s, 1 -> pass, 2800, 4.5 s, 1
- `suspended_owner_ends`: fails live_workers/4, 466, 5.2 s, 1 -> fails result_in/3, 1466, 6.6 s, 2 (**verdict**)
- `timeout_caught_ends`: fails live_workers/4, 22047, 45.8 s, 2 -> fails live_workers/4, 59525, 148.2 s, 2
- `hang_kill_zip`: pass, 839, 3.1 s, 1 -> fails NoCrash, 1063, 6.4 s, 2 (**verdict**)
- `max_children`: fails Deadlock, 4256, 12.2 s, 2 -> fails Deadlock, 10057, 21.2 s, 9 (**ends**)
- `max_children_hanging`: pass, 1050, 3.2 s, 1 -> pass, 1583, 3.6 s, 1
- `sup_dies`: not finished, 600.8 s, ? -> not finished, 600.7 s, ? (**ends unknown**)
- `sup_dies_link`: not finished, 600.7 s, ? -> not finished, 600.6 s, ? (**ends unknown**)
- `zip_crash`: pass, 919, 3.4 s, 1 -> fails NoCrash, 1515, 7.2 s, 3 (**verdict**)
- `foreign`: pass, 57026, 40.2 s, 1 -> fails NoCrash, 42207, 65.8 s, 8 (**verdict**)
- `foreign_down`: pass, 591, 3.1 s, 1 -> fails result_in/3, 1256, 6.5 s, 2 (**verdict**)
- `foreign_exit`: pass, 591, 3.1 s, 1 -> fails result_in/3, 1256, 6.4 s, 2 (**verdict**)

### task_supervisor, 29

- `supervised_tasks_race`: pass, 3628, 3.9 s, 2 -> pass, 6648, 5.8 s, 2
- `supervised_tasks_cancel`: pass, 747, 2.4 s, 1 -> pass, 1209, 3.0 s, 1
- `supervised_tasks_returned`: pass, 727, 2.5 s, 1 -> pass, 1172, 2.9 s, 1
- `supervised_tasks_linked`: fails Deadlock, 600, 4.7 s, 1 -> fails Deadlock, 745, 4.6 s, 1
- `supervised_tasks_independent`: pass, 462, 2.3 s, 1 -> pass, 651, 2.4 s, 1
- `supervised_tasks_shutdown`: pass, 123, 2.0 s, 1 -> fails result_in/3, 314, 4.1 s, 2 (**verdict**)
- `supervised_tasks_brutal`: fails result_in/3, 106, 3.7 s, 1 -> fails result_in/3, 168, 3.9 s, 1
