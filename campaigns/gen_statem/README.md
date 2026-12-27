# OTP's `gen_statem`: GLA+'s model against the BEAM

A campaign run by choice, outside the test suite, `scripts/check.sh` and the
matrix. It has the form of `campaigns/supervisor/`, with one difference.

**A model, not the source.** `gen_statem.erl` is not what is checked: the
kernel has a model of it (`SmStep`, `SmResult`, `SmEnter`, `SmFlush` in
`priv/tla/GlaKernel.tla`). So the first question here is whether that model is
right. Each scenario is a small state machine and a driver; the set of all
outcomes of the model (exhaustive) is compared with the outcomes of the same
code on the BEAM. The second question is what `gen_statem` itself does
against its documentation.

**The source route does not work** (`gaps/source.exs`, the installed file with
the module renamed, the smallest program):

- `gen_statem:start_link/3` stops at `proc_lib:start_link/5` in `gen.erl`: unsupported;
- `gen_statem:init_it/6`, called directly, stops at `proc_lib:init_ack/2`: unsupported;
- the loop alone (`enter_loop/4`) is not translated: no end after 250 s with the file as it is, nor after 60 s without its `inline` directives, nor after 30 s when `error_info/7`, the callback module actions and the timeout options are cut out as well. The loop is some 25 functions of up to 14 arguments that call each other in tail position, with receives, timers, replies and the callback in them. Which of them it is was not found.

## Running it

    sh campaigns/gen_statem/run.sh 28          # Elixir 1.20.5 / OTP 28.5.0.11, with the mutants
    sh campaigns/gen_statem/run.sh 29          # 1.21.0-rc.0 / OTP 29.2.1
    MUTANTS=only sh campaigns/gen_statem/run.sh 28     # after a run without it
    GS_CLOCK=false MUTANTS=no sh campaigns/gen_statem/run.sh 28
    sh campaigns/gen_statem/one.sh 28 200 p_concurrent H sync                # one scenario
    mix run --no-compile campaigns/gen_statem/random.exs 2 10                # seed, checks
    mix run --no-compile campaigns/gen_statem/gaps/slow_enter_call.exs       # a gap
    elixir campaigns/gen_statem/beam/same_time.exs 2000                      # no dependencies

(The `mix run` lines need the environment of `env.sh`.) One line for each
check: area, name, callback module, mode, verdict, distinct states, seconds,
number of outcomes in the model and on the BEAM. `SAME`: the two sets are
equal. The outcomes with their counts are in
`_gla/gen_statem/OTP/NAME.MODULE.MODE.txt`.

- `client.ex`: a machine whose reactions are data (`GS.React`), the callback modules around it, the driver (`GS.C`). `H` is `handle_event_function`, `S` `state_functions`, `HE` and `SE` the same with `state_enter`, `HN` is `H` without `terminate/3`
- `scenarios.exs`: the scenarios, numbered as in "What was checked"
- `compare.ex`, `check.exs`: the comparison; `jitter.ex`: where the drivers wait for a random moment on the BEAM
- `random.exs`: random machines and events
- `mutants.exs`, `mutants.txt`: copies of the kernel with one rule broken, and a scenario that has to catch each
- `gaps/`: the smallest program of each gap; `beam/`: standalone scripts

An outcome is: what the driver's steps gave (replies, exits of calls), every
event the machine saw with its state, in order, `terminate/3` with reason,
state and a counter in the data, the exit, and what helper processes got.

## What was checked

1. Postponed events (`p_*`): order of retries and of `next_event`, postponed again, a retried event that changes the state again, `{:postpone, false}`, calls postponed and answered later, internal events, timeouts of 0 and `init/1`.
2. State enter calls (`e_*`): when they are made, data, replies, timeouts, what they may not return, exceptions, stops, enter calls that take time (`e_slow_*`).
3. Timeouts (`t_*`): what cancels and keeps each kind, `:update`, `:cancel`, several of one kind in a list, 0 against the mailbox and each other, timeouts that fire while the callback is busy, equal times, races with an event.
4. Replies (`r_*`): every result form, several replies, late replies with `T`, `{:clean_timeout, T}` and `{:dirty_timeout, T}`, dead callers, `:stop_and_reply`, a bad action after a reply.
5. The end (`s_*`): every stop, exceptions, `init/1` that fails, exits of the parent and of others, `:gen_statem.stop/1,3` alone and against events, `terminate/3` that fails or takes time, calls left behind.
6. `send_request` and what belongs to it: unsupported (below).

OTP 28.5.0.11, `async_signals: false`, `clock: :quiet`:

| Area | Scenarios | Programs | Same | Model lacks a BEAM run | Model only | Unsupported |
|---|---|---|---|---|---|---|
| 1. Postponed events | 22 | 66 | 66 | 0 | 0 | 0 |
| 2. State enter calls | 39 | 78 | 66 | 10 | 0 | 2 |
| 3. Timeouts | 53 | 126 | 124 | 0 | 2 | 0 |
| 4. Replies | 33 | 77 | 73 | 0 | 2 | 2 |
| 5. The end | 45 | 100 | 100 | 0 | 0 | 0 |
| 6. Requests | 6 functions | 6 | 0 | 0 | 0 | 6 |
| Together, 1 to 5 | 192 | 447 | 429 | 10 | 4 | 4 |

"Programs" are pairs of a scenario and a callback module. Besides, on OTP 28:

- the same with `async_signals: true` (modules H, HE, HN), and the state enter scenarios in code that has the atom `:update`, for which the kernel has a way of its own: no other difference, and the `e_slow_*` ones are gone with that atom;
- the scenarios with time with `clock: false` and `clock: true`: the model has more outcomes, as it should; those of the BEAM it lacks are the ones of `gaps/enter_call_reason.exs`, and with `clock: true` `e_slow_two_timeouts`. `p_concurrent` with `clock: true` did not finish in 100 s, and `p_call_answered_from_a` and `r_two_callers` can answer there before the call has come, which is unsupported;
- `random.exs`, seeds 1 to 6, 10 checks each: 464 random programs, 12 runs of each on the BEAM. The model had every outcome, and in 4 of the 160 of the last two seeds, where it was counted, some more. Two checks of 8 programs gave no result: a full mailbox (the bound is higher now) and TLC's limit.

## GLA+ gaps

### The model lacks a run of the BEAM (a pass can be false)

- `gaps/slow_enter_call.exs`: **the timeouts of a callback start before the state enter call that follows it.** `gen_statem` starts them after it. If the enter call takes time (a sleep, a call to another process) the model's timeout comes too early: due at 50 ms in place of 150, it is before a message of 125 ms, on the BEAM after it (100 of 100). Only with a clock, and only where the code does not have the atom `:update`: with it the kernel holds the timeouts back since step 194. Scenarios `e_slow_timeout`, `e_slow_init`, `e_slow_two_timeouts`. With `clock: true` too: two timeouts, one of the callback and one of the enter call, come in the wrong order.
- `gaps/enter_call_reason.exs`: **the reason after two bad actions of a state enter call is the wrong one.** `{:postpone, true}`: `bad_action_from_state_function` on the BEAM, `bad_state_enter_action_from_state_function` in the model; `{:next_event, type, _}` with a type that is none: the other way round. It matters only to a program that looks at the reason.
- `gaps/odd_call.exs`: **a `$gen_call` message written by hand whose `From` is no `{pid, tag}`** is an event `{:call, From}` on the BEAM and an `:info` in the model. (With a GenServer the check stops.)

### The model has a run the BEAM did not show (a false alarm)

- `t_same_time`: **timeouts with the same time in one list of actions** come in every order in the model. On the BEAM they came in the opposite order of the list each time (1,000 runs a module, and `beam/same_time.exs`). The timers are started a moment apart, so this is what happens and nothing that is promised.
- `r_zero_timeout` is no gap: a call with the timeout 0 that gets its reply is rare on the BEAM, not impossible. `beam/zero_timeout_call.exs`: 192 of 200,000 (OTP 28), 271 (OTP 29).

### Unsupported: the check stops

`gaps/unsupported.exs` has a function for each, with what the BEAM gives:

- `repeat_state` as the result of a state enter call. The message says "it has no end"; with new data it can have one (`e_loop`; the documentation allows it);
- `:gen_statem.send_request/2,4`, `receive_response`, `wait_response`, `check_response`, `reqids_*`: all of area 6;
- `:gen_statem.reply/1`, `start_monitor`, `enter_loop`, the start option `hibernate_after`;
- timeouts with options (`{:state_timeout, time, content, opts}`, also with `[]`), the callback module actions, `{:reply, from, _}` with a `from` that is none, any other unknown action (on the BEAM the machine ends);
- `:sys.replace_state/2`, `:sys.suspend/1`; `call/3` with a timeout that is none (`r_other_timeout`; on the BEAM `badarg`).

`{:local, name}`, the options `timeout` and `spawn_opt`, `:sys.terminate/2` and a call to itself work and agree.

## Findings: OTP's behaviour, confirmed on the BEAM

`gen_statem.erl` of 28.5.0.11 and 29.2.1 differ in documentation only. The
model has the first two; the third is unsupported, and for the last it has
every order. A few searches of OTP's issue tracker showed nothing about them.

- **`{:timeout, :update, content}` never updates** (`beam/event_timeout_update.exs`, `t_update_event`). The documentation: the content of the event timeout "can be updated [...] without affecting the time of expiry". Any event cancels the event timeout, and so does the one whose callback returns the update; so none is ever running, and a timeout event comes at once. A timeout of 200 ms updated after 50 ms, 200 runs a row: at once in 200 of 200 on both releases; `:state_timeout` and `{:timeout, name}` keep their time, 200 of 200 each.
- **After an exception in a state enter call `terminate/3` is given the old state and data** (`beam/enter_call_raises.exs`, `e_raise`, `e_exit`, `e_raise_repeat`). The callback goes from `:a` to `:b` with new data, and the enter call of `:b` raises or exits: `terminate/3` gets `:a` and the data from before, so what the callback had put into the data (a port, a monitor) is not there to be cleaned up. After `{:stop, reason}` or a bad return of the same enter call it gets `:b` and the new data. 200 of 200 for each of the four, both releases. The documentation does not say which.
- **A state enter call that returns `repeat_state` is repeated with the old state** (`beam/repeated_enter_call.exs`). The documentation: `OldState =:= State` "will happen when repeating the state enter call". That is so after an event that returns `repeat_state`. When the enter call after a change from `:a` to `:b` returns it, each repetition has `:a` as `OldState`. 200 of 200, both releases.
- **Timeouts with the same time come in the opposite order of the list** (`beam/same_time.exs`). "Actions are executed in the containing list order"; three named timeouts in one list, 2,000 runs a row, both releases: with the time 0 first, second, third in 2,000; with 1 ms and with 20 ms third, second, first in 2,000. A surprise; no order is promised for timers.

## What held

No difference between the model and the BEAM, and none to the documentation:

- after a change of state: inserted events, then the postponed ones in the order of arrival, then timeouts of 0, then the mailbox; what is inserted while a postponed event is handled comes before the other postponed ones;
- `repeat_state` and `next_state` to the same state retry nothing and keep the state timeout; the last of `:postpone` and `{:postpone, false}` counts;
- an event timeout ends with any event, also an internal, a retried and a timeout one, not with `:sys.get_state` and not with a cancelled timer that was in the mailbox;
- the last timeout of a kind in a list counts; one that has fired and waits in the mailbox can still be cancelled, replaced or updated;
- a late reply never reaches the caller's mailbox, with any form of the timeout, and the location in the exit has the timeout as it was given;
- `terminate/3` gets the reason without the stack trace; with a bad action it gets the state the machine was going to; a value it throws is ignored, an exception replaces the reason of the exit;
- the exit of the parent ends the machine only after its own queue is empty, timeouts of 0 included.

## Mutants

`mutants.exs` makes 51 copies of the kernel, each with one rule of the model
broken. `mutants.txt` has one for each of the 183 scenarios that agree, and
each mutant at least once: 191 checks. None survives (in the last whole run
four did; they were replaced, and those four run again). The nine scenarios without one differ or stop already with the unchanged kernel. Some
mutants are weak: `events_renamed` (13 scenarios) gives every cast another
type, so it shows that the comparison sees the event, not that the rule the
scenario is about is tested.

## Not checked, not finished

- Several nodes; `code_change/4`, `format_status`; `:global` and `:via` names; the reports the machine logs; `statems:` (machines that exist from the start): all here are started by the driver. That hibernation is only accepted, not observed.
- OTP 27: 27.3.4.21 ran the modules H, HE and HN only (227 programs): the same verdicts, and the first four scripts in `beam/` give the same (60 runs). Findings of OTP 27 alone: none.
- The BEAM side is a sample: 60 runs where one outcome is expected, 400 to 2,000 where there are several. A rare outcome the model lacks may have been missed. On a loaded machine pauses are longer than asked for; an outcome the model lacks counts here only if a second, quieter round has it too.
- Equal times and code that takes longer than the pauses of 10 ms and more are outside what `clock: :quiet` says.

## Results

Distinct states on OTP 28 (H, HE or HN, sync); no check took more than 9 s.
Where the verdict is not `SAME` it is there.

1. Postponed events: `p_again_in_b` 148, `p_call` 66, `p_call_answered_from_a` 150, `p_change_and_next_event` 90, `p_concurrent` 12539, `p_false_last` 27, `p_from_init` 38, `p_info` 56, `p_internal` 94, `p_internal_after_postponed` 84, `p_left` 62, `p_next_event_first` 137, `p_order` 95, `p_postponed_twice_then_back` 161, `p_repeat` 54, `p_retried_changes_state` 144, `p_same_state` 54, `p_true_last` 37, `p_two_calls` 5347, `p_types` 173, `p_with_change` 39, `p_zero_timeout` 114.

2. State enter calls: `e_bad_return` 40, `e_change` 55, `e_data` 34, `e_event_timeout` 28, `e_exit` 40, `e_init` 69, `e_init_replaces` 17, `e_loop` 27 (unsupported), `e_next_event` 40, `e_next_event_bad_type` 40 (model lacks 1, only 1), `e_other_state` 40, `e_other_state_init` 21, `e_postpone` 40, `e_postpone_true` 40 (model lacks 1, only 1), `e_postponed_and_zero` 100, `e_raise` 40, `e_raise_init` 21, `e_raise_repeat` 40, `e_repeat` 71, `e_repeat_data` 55, `e_reply` 16, `e_same` 41, `e_slow_init` 31 (model lacks 1, only 1), `e_slow_old_timer` 43, `e_slow_raise` 32, `e_slow_repeat_cancel` 37, `e_slow_throw` 36, `e_slow_timeout` 42 (model lacks 1, only 1), `e_slow_two_timeouts` 37 (model lacks 1, only 1), `e_stop` 48, `e_stop_and_reply` 34, `e_stop_data` 40, `e_stop_init` 21, `e_throw` 40, `e_timeouts` 46, `e_two_replies` 31, `e_unpostpone` 66, `e_unpostpone_beside_internal` 100, `e_zero_order` 95.

3. Timeouts: `t_bare_infinity` 27, `t_cancel_none` 27, `t_event_by_cast` 27, `t_event_by_change` 27, `t_event_by_get_state` 30, `t_event_by_info` 27, `t_event_by_internal` 51, `t_event_by_named` 22, `t_event_by_postponed` 37, `t_event_by_state_zero` 24, `t_event_fires` 34, `t_event_kept_by_stale` 27, `t_fired_in_order` 44, `t_fired_then_cancelled` 28, `t_fired_then_changed` 30, `t_fired_then_restarted` 34, `t_fires_while_postponed` 39, `t_get_state` 35, `t_hibernate` 39, `t_hibernate_bad` 34, `t_init` 21, `t_init_bare` 15, `t_last_cancel` 22, `t_last_update` 34, `t_last_wins` 28, `t_named_cancel` 27, `t_named_kept` 54, `t_named_restart` 44, `t_negative` 34, `t_no_time` 34, `t_own_timer` 25, `t_race_cast` 73, `t_race_change` 73, `t_same_time` 232 (model only 5), `t_state_change` 27, `t_state_change_and_back` 37, `t_state_keep` 33, `t_state_new_one` 44, `t_state_repeat` 33, `t_state_same` 33, `t_update_event` 45, `t_update_fired` 44, `t_update_none` 53, `t_update_running` 50, `t_update_state_change` 45, `t_update_then_time` 33, `t_update_zero` 53, `t_zero_after_postponed` 90, `t_zero_bare` 38, `t_zero_before_mailbox` 53, `t_zero_cancelled_by_change` 53, `t_zero_event_alone` 32, `t_zero_in_zero` 87.

4. Replies: `r_after_next_event` 48, `r_bad_after` 31, `r_bye` 31, `r_bye_bad` 31, `r_bye_data` 31, `r_bye_no_reply` 19, `r_bye_none` 16, `r_bye_two` 4942, `r_call_as_event` 16, `r_dead_caller` 43, `r_dies` 19, `r_dies_waiting` 120, `r_from_internal` 16, `r_from_timeout` 18, `r_in_time_clean` 17, `r_keep` 13, `r_keep_and_data` 13, `r_late` 30, `r_late_clean` 21, `r_late_dirty` 21, `r_next` 13, `r_no_process` 29, `r_order` 30, `r_other_timeout` 5 (unsupported), `r_race_timeout` 49, `r_raw_cast` 16, `r_raw_tag` 17, `r_repeat` 13, `r_reply_2` 29, `r_twice` 29, `r_two_callers` 245, `r_two_clients` 734, `r_zero_timeout` 25 (model only 1).

5. The end: `s_api` 39, `s_api_busy` 53, `s_api_none` 26, `s_api_queued` 50, `s_api_race` 535, `s_api_race_call` 250, `s_api_reason` 27, `s_api_two` 328, `s_bad_event_type` 34, `s_bad_return` 34, `s_boom` 34, `s_calls_left` 75, `s_data` 34, `s_enter_state_in_terminate` 37, `s_error` 34, `s_exit` 34, `s_init_bad` 10, `s_init_bad_action` 19, `s_init_error` 10, `s_init_exit` 10, `s_init_ignore` 10, `s_init_raise` 10, `s_init_stop` 10, `s_init_throw` 15, `s_init_unlinked` 9, `s_no_parent_exit` 40, `s_normal` 34, `s_other_exit` 38, `s_other_exit_no_trap` 21, `s_parent_exit` 78, `s_parent_exit_kill` 19, `s_parent_exit_no_trap` 18, `s_parent_exit_normal` 41, `s_parent_exit_queued` 68, `s_raise` 34, `s_shutdown` 34, `s_stop` 40, `s_terminate_exit` 34, `s_terminate_raise` 34, `s_terminate_raise_api` 27, `s_terminate_raise_reply` 31, `s_terminate_slow` 30, `s_terminate_throw` 34, `s_throw` 51, `s_throw_bad` 34.
