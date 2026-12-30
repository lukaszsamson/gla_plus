# OTP's `supervisor`, checked from its own source

A campaign run by choice, outside the test suite, `scripts/check.sh` and the
matrix. It has the form of `campaigns/dynamic_supervisor/`.

**Source, not a model.** GLA+ has no written model of `supervisor`
(`lib/gla_plus/models/` has none). Every result here is about the unmodified
`supervisor.erl` of the OTP release that runs, translated as the callback
module of a `gen_server`, called through Elixir's `Supervisor`. Nothing had to
be worked around and nothing is stubbed. `gen_server`, `gen`, links, monitors,
timers and the logger macros are GLA+'s model. So there was no source and
model to compare; what was compared is the source under GLA+ with the BEAM.

## Running it

    sh campaigns/supervisor/run.sh 28          # Elixir 1.20.5 / OTP 28.5.0.11, with the mutants
    sh campaigns/supervisor/run.sh 29          # 1.21.0-rc.0 / OTP 29.2.1
    MUTANTS=only sh campaigns/supervisor/run.sh 28
    sh campaigns/supervisor/one.sh 28 260 term_strands_all sync           # one scenario
    elixir campaigns/supervisor/beam/pending_siblings.exs 200             # no dependencies

`one.sh` does not compile: it uses the build that `run.sh` makes, so run
`run.sh` for that release once first.

One line for each check: number and name, mode, verdict, distinct states,
seconds, number of different ends. The report with the trace is in
`_gla/supervisor/OTP/NAME.MODE.txt`. "sync" is `async_signals: false`, "async"
is `true`: only there can the supervisor hear of a child's end later than
somebody else.

- `client.ex`: children and callers (`SV.C`), the callback module (`SV.Sup`), the laws (`SV.P`)
- `scenarios.exs`: the scenarios, numbered as in "What was checked"
- `mutants.exs`, `mutants.txt`: broken (and repaired) copies of `supervisor.erl`, and which scenario has to catch each
- `beam/`: standalone scripts; `gaps/`: the smallest scenario of a GLA+ gap

The children are plain linked processes. A child whose restart fails is one
whose start function says `{:error, :nope}` (`flaky`).

## What was checked

1. Restart intensity: with `max_restarts: 1` one crash is survived (`within_*`) and a second one ends the supervisor and all children, with no start more (`exceeded_*`), for the three strategies. Failed starts count: one crash and two failed starts pass with 3 and not with 2 (`failed_starts_*`). Crashes 6 s and 1.5 s apart (`crashes_*`). `leads_to:` a crash leads to a new child; `eventually:` a child that never starts again ends the supervisor.
2. Shutdown: reverse start order (`stop_order`), with a child that needs exactly its time and a `:brutal_kill` (`stop_slow`), one that never stops (`stop_stubborn`), `:infinity` (`stop_infinity`), one that crashes at any moment of the stop (`stop_vs_exit`), a supervisor killed at any moment of its stop (`stop_killed`), a parent that ends (`parent_ends`), a start that fails half way (`start_fails`).
3. Who is stopped and started, in which order (`all_order`, `rest_order`), two deaths at once (`*_two_deaths*`), a death while the restart of a sibling fails and is tried again (`*_death_while_restarting`).
4. `auto_shutdown`: the end that counts and those that do not (`any_*`), two in turn (`all_in_turn`), one that ends while the other restarts (`all_while_restarting`) or waits behind a sibling (`all_while_pending`).
5. `terminate_child`, `restart_child`, `delete_child`, `start_child` just after a crash, with a restart that fails, and against each other (`term_*`, `restart_*`, `delete_*`, `start_vs_crash`): the answers, and in every state no more than one process for the child.
6. `which_children` and then `count_children` after a crash (`look_*`).

## Findings: OTP's behaviour, confirmed on the BEAM

### Siblings that wait for a restart are treated as if they had been terminated on purpose

`one_for_all` and `rest_for_one`. A child a crashes, its siblings are stopped,
and a's start fails. The supervisor marks a as `{restarting, _}` and tries
again. The siblings that are to be started after a are `undefined`
(`restart_multiple_children/3`), the same as after `terminate_child/2`. All
that follows is this one cause, on OTP 28.5.0.11 and 29.2.1.

- **`terminate_child(a)` strands the siblings** (`term_strands_all`, `term_strands_rest`). It returns `:ok` and turns a's `restarting` into `undefined`, so the retry finds nothing to do. Nobody starts b again: the supervisor lives, and its permanent child b, whose end nobody asked for, stays down. Had a been running, b would have been left running.
- **`delete_child(b)` returns `:ok`** (`delete_pending`), and b is gone for good. The documentation says `{error,restarting}` for a child that "is about to be restarted".
- **`restart_child(b)` starts b** while a is down (`restart_pending`), instead of `{error,restarting}`: under `rest_for_one` a child runs without the one it depends on.
- **`which_children` says `undefined` for b** (`look_pending`). The documentation has `restarting` "if the process is about to be restarted".
- **`auto_shutdown: :all_significant` shuts down too early** (`all_while_pending`): a significant child that waits behind a sibling counts as ended, so the normal end of the other one ends the supervisor. A significant child whose *own* start fails counts as there (`all_while_restarting` passes).

`beam/pending_siblings.exs 200`, 200 supervisors a row. The same on both releases:

- which: `:undefined` in 200 of 200 (`one_for_all`) and 200 of 200 (`rest_for_one`); `one_for_one`: b runs, 200 of 200
- delete: `:ok`, no b at the end, 200 and 200; `one_for_one`: `{:error, :running}`, 200
- restart: b started while a is `:restarting`, 200 and 200; `one_for_one`: `{:error, :running}`, 200
- terminate: `:ok`, supervisor alive, b still down 300 ms later, 200 and 200; `one_for_one`: b runs, 200
- shutdown (`rest_for_one`): ended with `:shutdown`, 200 of 200; control with `one_for_one`: lives and has b again, 200 of 200

OTP 27.3.4.21 has the same code and the same counts; not pursued.

The documentation of `terminate_child/2` does not mention the siblings. The
design principles say that a child stopped because of a sibling does not
trigger an automatic shutdown, and that the end of the "last active"
significant child does; they do not name the case. The copy `fixed_pending`
marks the waiting siblings as `restarting` and lets the retry go on with the
next one; all six scenarios pass with it. It is a check of the cause, not a
proposed patch: under `one_for_all` it starts the terminated a again as well.
A few searches of OTP's issue tracker showed nothing about it.

### `rest_for_one`: two deaths at once are one restart or two

`rest_two_deaths`: a and b (after a) crash together with `max_restarts: 1`. If
the supervisor hears of a first, it restarts both and has used one restart. If
it hears of b first, it uses two and gives up. With `one_for_all` it is always
one (`all_two_deaths`), and with `max_restarts: 2` both ways end well
(`rest_two_deaths_enough`). A surprise more than a defect: the limit counts
what the supervisor does. `beam/two_deaths.exs 2000`, gave up, of 2,000:

- `rest_for_one`, a told first: 67 (OTP 28), 35 (OTP 29); b told first: 1,985 and 1,982
- `one_for_all`: 0 in each of the four rows

### `max_seconds` can be almost a second longer

`crashes_rounded`; known from `campaigns/dynamic_supervisor/`. Whole seconds,
compared so that a restart exactly `max_seconds` old counts.
`beam/window_rounded.exs 100`, `max_restarts: 1, max_seconds: 1`, gave up, of 100 (OTP 28, OTP 29):

- crashes 900 ms apart: 96, 90; 1200 ms: 84, 60; 1500 ms: 55, 57; 1800 ms: 27, 15; 2100 ms: 0, 0

(Rows 900 ms: the pause is longer than asked for under load.) The copy
`fixed_window` counts milliseconds and passes.

### A child that is known to be gone is still listed

`look_noproc`, async; the same as for `DynamicSupervisor`. A caller knows that
a temporary child has ended, and the supervisor has not handled its `:EXIT`.
`which_children/1` has the dead pid and `count_children/1` its spec, but it is
never counted as active: OTP's supervisor asks `is_process_alive/1`, and
`DynamicSupervisor` does not. `beam/known_dead.exs 20000`, of 20,000 rounds a
row (OTP 28, OTP 29):

- the name is free: listed 54, 144; spec counted 116, 141; active 0, 0
- a monitor asked for after that says `:noproc`: listed 5, 55; spec counted 0, 23; active 0, 0

### Documented, and worth knowing

`term_sibling_crash`: under `one_for_all` a child that `terminate_child/2`
stopped with `:ok` is started again when a sibling crashes. The documentation
says that it "can later be restarted by the supervisor".

## Counterexamples of the model that the BEAM did not show

(It does if the supervisor has an `off_heap` mailbox and many senders:
`campaigns/local_order/beam/known_dead.exs`.)

- **The caller has the `:DOWN` of a child it monitored in time, and the supervisor does not have the `:EXIT`** (`look_restarting`, `look_pending`, async: `which_children` lists the dead pid). `beam/known_dead.exs`, rows "down": 0 of 20,000 for each of the three questions, on both releases. Nothing more was tried here. `campaigns/dynamic_supervisor/README.md` has more attempts and the reason: the BEAM signals a dead process's links before its monitors. (`look_pending` fails sync too, for the finding above.)

## What held

No counterexample to these, apart from the findings:

- the supervisor gives up at the first restart above `max_restarts`, never before; failed starts count; nothing is started after that, and no child is left;
- children stop in reverse start order, one after the other, also when one is killed, or is slow; the one that crashes by itself during the stop is the only one out of turn;
- no child outlives the supervisor that is stopped, gives up, loses its parent or fails to start; none that does not trap exits outlives a kill of the supervisor during its stop;
- `one_for_all` and `rest_for_one` stop and start the right children in the right order, also with a second death at any moment of the first restart: at the end all run, started in the order of the table;
- a significant child ends the supervisor only if it ended by itself for good: not after a crash of a `:transient` one, not after `terminate_child/2`. If it ends normally at the moment a sibling's crash restarts all, either may win (`any_vs_all_restart`): the supervisor ends, or the child is started again;
- after `terminate_child/2` returned `:ok` under `one_for_one` the child is down and stays down, also if its restart was being tried;
- never two processes for one child; `restart_child/2` and `delete_child/2` say `running` or `restarting` beside a crash, `start_child/2` with the same id `already_started` or `already_present`; of a delete and a restart, or of two restarts, one wins;
- `count_children/1` asked after `which_children/1` can already tell a later moment: `restarting` in the first, two active in the second (`look_restarting`).

## GLA+ gaps

- `gaps/two_generators.exs`: an Erlang comprehension with two generators (`[X || L <- Lists, X <- L]`) stops the check: "a letrec inside another letrec". Elixir's `for` with two generators passes. `supervisor.erl` has none; it was met in a repair (`fixed_pending`), which was then written without it.
- The order links before monitors, above, is not in the model (listed in `campaigns/dynamic_supervisor/README.md`).

## Shared laws

`GlaPlus.Laws.result_in/2` and `live_workers/1` are in nearly every scenario.
Needed more than once, and not in `Laws`:

- the living supervisor's table names exactly the children that live (`table_right/1`; `campaigns/dynamic_supervisor/` has the same), and in the order in which they were started (`in_order/1`);
- the processes started during the run ended in this order, from `lifecycle: true` (`exits_are/2`, `exits_in/2`), and that one with this reason (`ended_with/3`);
- the pair of two callers' answers is one of these (`pair_in/2`; `one_each/3` there).

## Not checked, not finished

- Every scenario finished within its limit on every pair it ran on. They are small: one supervisor, at most three children, two callers. The first run of `all_death_while_restarting` (async) ran out of processes; it has 15 now.
- OTP 27: sync only, no mutants. The mutants ran on OTP 28 only.
- `rest_two_deaths` has no mutant: it fails on the source itself; `rest_two_deaths_enough` has one.
- The first version of `beam/pending_siblings.exs`, run on OTP 28 under a load of about 100, had b `undefined` at the last look in 3 of 200 rounds of the row "restart, `one_for_all`". It did not record a. The present version does, and did not show it again (0 of 200 in each run, 0 of 6,000 in one run of this row alone). Not explained; a slow round is a guess.
- The reports the supervisor logs, names, `code_change/3`, `simple_one_for_one`, children that are supervisors or GenServers, `which_child/2` and `supervisor:stop/1,3` (new in 28 and 29), several nodes.

## Results

27 is Elixir 1.19.7 / OTP 27.3.4.21, 28 is 1.20.5 / 28.5.0.11, 29 is
1.21.0-rc.0 / 29.2.1. Distinct states, and seconds of the whole check on a
loaded machine. The count of a failed check is where TLC stopped.

- `crashes_apart` (1)
  - sync: 28: pass, 100 states, 2.4 s; 29: pass, 100 states, 2.7 s; 27: pass, 89 states, 2.5 s
  - async: 28: pass, 184 states, 2.4 s; 29: pass, 184 states, 2.8 s
- `crashes_rounded` (1)
  - sync: 28: fails result_in/3, 65 states, 3.9 s; 29: fails result_in/3, 65 states, 4.7 s; 27: fails result_in/3, 60 states, 4.0 s
  - async: 28: fails result_in/3, 117 states, 4.1 s; 29: fails result_in/3, 117 states, 4.6 s
- `eventually_gives_up` (1)
  - sync: 28: pass, 50 states, 2.4 s; 29: pass, 50 states, 3.0 s; 27: pass, 47 states, 2.3 s
  - async: 28: pass, 55 states, 2.4 s; 29: pass, 55 states, 2.8 s
- `exceeded_all` (1)
  - sync: 28: pass, 252 states, 2.4 s; 29: pass, 252 states, 2.8 s; 27: pass, 250 states, 2.2 s
  - async: 28: pass, 764 states, 2.8 s; 29: pass, 764 states, 3.4 s
- `exceeded_one` (1)
  - sync: 28: pass, 178 states, 2.3 s; 29: pass, 178 states, 2.9 s; 27: pass, 176 states, 2.2 s
  - async: 28: pass, 576 states, 2.7 s; 29: pass, 576 states, 3.4 s
- `exceeded_rest` (1)
  - sync: 28: pass, 532 states, 2.6 s; 29: pass, 532 states, 3.2 s; 27: pass, 530 states, 2.5 s
  - async: 28: pass, 1576 states, 3.7 s; 29: pass, 1576 states, 4.3 s
- `failed_starts_count` (1)
  - sync: 28: pass, 84 states, 2.2 s; 29: pass, 84 states, 2.7 s; 27: pass, 76 states, 2.1 s
  - async: 28: pass, 129 states, 3.2 s; 29: pass, 129 states, 2.8 s
- `failed_starts_exceed` (1)
  - sync: 28: pass, 188 states, 2.4 s; 29: pass, 188 states, 3.0 s; 27: pass, 186 states, 2.2 s
  - async: 28: pass, 358 states, 3.8 s; 29: pass, 358 states, 3.0 s
- `leads_to_restart` (1)
  - sync: 28: pass, 53 states, 2.4 s; 29: pass, 53 states, 3.0 s; 27: pass, 47 states, 2.2 s
  - async: 28: pass, 57 states, 3.0 s; 29: pass, 57 states, 2.9 s
- `within_all` (1)
  - sync: 28: pass, 133 states, 2.3 s; 29: pass, 133 states, 2.6 s; 27: pass, 128 states, 2.1 s
  - async: 28: pass, 315 states, 3.6 s; 29: pass, 315 states, 3.0 s
- `within_one` (1)
  - sync: 28: pass, 87 states, 2.3 s; 29: pass, 87 states, 2.7 s; 27: pass, 82 states, 2.1 s
  - async: 28: pass, 167 states, 3.3 s; 29: pass, 167 states, 2.7 s
- `within_rest` (1)
  - sync: 28: pass, 261 states, 2.5 s; 29: pass, 261 states, 2.9 s; 27: pass, 256 states, 2.3 s
  - async: 28: pass, 617 states, 4.2 s; 29: pass, 617 states, 3.4 s
- `parent_ends` (2)
  - sync: 28: pass, 64 states, 2.3 s; 29: pass, 64 states, 2.7 s; 27: pass, 63 states, 1.9 s
  - async: 28: pass, 86 states, 3.5 s; 29: pass, 86 states, 2.5 s
- `start_fails` (2)
  - sync: 28: pass, 29 states, 2.3 s; 29: pass, 29 states, 2.6 s; 27: pass, 28 states, 1.9 s
  - async: 28: pass, 43 states, 3.4 s; 29: pass, 43 states, 2.4 s
- `stop_infinity` (2)
  - sync: 28: pass, 1352 states, 3.2 s; 29: pass, 1352 states, 3.8 s; 27: pass, 402 states, 2.4 s
  - async: 28: pass, 1802 states, 5.5 s; 29: pass, 1802 states, 4.0 s
- `stop_killed` (2)
  - sync: 28: pass, 1322 states, 3.2 s; 29: pass, 1322 states, 3.8 s; 27: pass, 1249 states, 3.1 s
  - async: 28: pass, 3014 states, 6.3 s; 29: pass, 3014 states, 5.3 s
- `stop_order` (2)
  - sync: 28: pass, 408 states, 2.5 s; 29: pass, 408 states, 3.0 s; 27: pass, 403 states, 2.3 s
  - async: 28: pass, 562 states, 3.6 s; 29: pass, 562 states, 3.0 s
- `stop_slow` (2)
  - sync: 28: pass, 5224 states, 5.7 s; 29: pass, 5224 states, 6.6 s; 27: pass, 1509 states, 3.3 s
  - async: 28: pass, 7861 states, 10.5 s; 29: pass, 7861 states, 8.9 s
- `stop_stubborn` (2)
  - sync: 28: pass, 282 states, 2.4 s; 29: pass, 282 states, 3.0 s; 27: pass, 277 states, 2.3 s
  - async: 28: pass, 372 states, 3.6 s; 29: pass, 372 states, 2.8 s
- `stop_vs_exit` (2)
  - sync: 28: pass, 4445 states, 5.1 s; 29: pass, 4445 states, 6.2 s; 27: pass, 4433 states, 4.9 s
  - async: 28: pass, 9571 states, 12.2 s; 29: pass, 9571 states, 10.3 s
- `all_death_while_restarting` (3)
  - sync: 28: pass, 14221 states, 18.1 s; 29: pass, 14221 states, 20.6 s; 27: pass, 14168 states, 17.6 s
  - async: 28: pass, 25897 states, 45.1 s; 29: pass, 25897 states, 39.9 s
- `all_order` (3)
  - sync: 28: pass, 307 states, 2.5 s; 29: pass, 307 states, 3.2 s; 27: pass, 302 states, 2.5 s
  - async: 28: pass, 765 states, 4.2 s; 29: pass, 765 states, 3.6 s
- `all_two_deaths` (3)
  - sync: 28: pass, 297 states, 2.5 s; 29: pass, 297 states, 3.1 s; 27: pass, 286 states, 2.5 s
  - async: 28: pass, 557 states, 3.7 s; 29: pass, 557 states, 3.1 s
- `rest_death_while_restarting` (3)
  - sync: 28: pass, 2884 states, 5.4 s; 29: pass, 2884 states, 6.1 s; 27: pass, 2864 states, 5.4 s
  - async: 28: pass, 4080 states, 10.0 s; 29: pass, 4080 states, 8.6 s
- `rest_order` (3)
  - sync: 28: pass, 307 states, 2.7 s; 29: pass, 307 states, 3.0 s; 27: pass, 302 states, 3.5 s
  - async: 28: pass, 765 states, 4.8 s; 29: pass, 765 states, 4.0 s
- `rest_two_deaths` (3)
  - sync: 28: fails result_in/3, 267 states, 4.4 s; 29: fails result_in/3, 267 states, 5.2 s; 27: fails result_in/3, 260 states, 6.1 s
  - async: 28: fails result_in/3, 432 states, 6.8 s; 29: fails result_in/3, 432 states, 5.6 s
- `rest_two_deaths_enough` (3)
  - sync: 28: pass, 283 states, 2.4 s; 29: pass, 283 states, 2.9 s; 27: pass, 272 states, 4.3 s
  - async: 28: pass, 447 states, 4.0 s; 29: pass, 447 states, 3.0 s
- `all_in_turn` (4)
  - sync: 28: pass, 204 states, 2.4 s; 29: pass, 204 states, 3.4 s; 27: pass, 202 states, 3.9 s
  - async: 28: pass, 444 states, 4.3 s; 29: pass, 444 states, 3.0 s
- `all_while_pending` (4)
  - sync: 28: fails result_in/3, 401 states, 4.6 s; 29: fails result_in/3, 401 states, 7.7 s; 27: fails result_in/3, 399 states, 10.2 s
  - async: 28: fails result_in/3, 575 states, 6.9 s; 29: fails result_in/3, 575 states, 6.3 s
- `all_while_restarting` (4)
  - sync: 28: pass, 155 states, 2.2 s; 29: pass, 155 states, 2.7 s; 27: pass, 150 states, 3.6 s
  - async: 28: pass, 191 states, 3.2 s; 29: pass, 191 states, 2.8 s
- `any_insignificant` (4)
  - sync: 28: pass, 61 states, 2.2 s; 29: pass, 61 states, 2.8 s; 27: pass, 56 states, 4.0 s
  - async: 28: pass, 99 states, 3.0 s; 29: pass, 99 states, 3.0 s
- `any_normal` (4)
  - sync: 28: pass, 100 states, 2.2 s; 29: pass, 100 states, 2.7 s; 27: pass, 98 states, 3.7 s
  - async: 28: pass, 196 states, 3.9 s; 29: pass, 196 states, 3.3 s
- `any_temporary_crash` (4)
  - sync: 28: pass, 100 states, 2.2 s; 29: pass, 100 states, 2.8 s; 27: pass, 98 states, 3.6 s
  - async: 28: pass, 196 states, 2.9 s; 29: pass, 196 states, 2.9 s
- `any_terminated` (4)
  - sync: 28: pass, 57 states, 2.2 s; 29: pass, 57 states, 2.7 s; 27: pass, 52 states, 2.7 s
  - async: 28: pass, 69 states, 3.0 s; 29: pass, 69 states, 2.3 s
- `any_transient_crash` (4)
  - sync: 28: pass, 79 states, 2.2 s; 29: pass, 79 states, 2.6 s; 27: pass, 74 states, 3.3 s
  - async: 28: pass, 129 states, 2.9 s; 29: pass, 129 states, 2.4 s
- `any_vs_all_restart` (4)
  - sync: 28: pass, 272 states, 2.4 s; 29: pass, 272 states, 2.9 s; 27: pass, 264 states, 3.1 s
  - async: 28: pass, 518 states, 3.2 s; 29: pass, 518 states, 2.7 s
- `delete_pending` (5)
  - sync: 28: fails result_in/3, 151 states, 4.0 s; 29: fails result_in/3, 151 states, 4.8 s; 27: fails result_in/3, 138 states, 5.5 s
  - async: 28: fails result_in/3, 325 states, 5.5 s; 29: fails result_in/3, 325 states, 6.1 s
- `delete_vs_crash` (5)
  - sync: 28: pass, 67 states, 2.3 s; 29: pass, 67 states, 2.7 s; 27: pass, 59 states, 3.5 s
  - async: 28: pass, 107 states, 3.0 s; 29: pass, 107 states, 3.2 s
- `delete_vs_restart` (5)
  - sync: 28: pass, 97 states, 2.3 s; 29: pass, 97 states, 2.9 s; 27: pass, 87 states, 3.9 s
  - async: 28: pass, 109 states, 2.8 s; 29: pass, 109 states, 2.9 s
- `restart_pending` (5)
  - sync: 28: fails result_in/3, 194 states, 4.1 s; 29: fails result_in/3, 194 states, 5.2 s; 27: fails result_in/3, 186 states, 6.0 s
  - async: 28: fails result_in/3, 380 states, 6.2 s; 29: fails result_in/3, 380 states, 6.2 s
- `restart_twice` (5)
  - sync: 28: pass, 113 states, 2.3 s; 29: pass, 113 states, 2.8 s; 27: pass, 103 states, 5.2 s
  - async: 28: pass, 125 states, 3.2 s; 29: pass, 125 states, 2.8 s
- `restart_vs_crash` (5)
  - sync: 28: pass, 67 states, 2.2 s; 29: pass, 67 states, 2.6 s; 27: pass, 59 states, 4.6 s
  - async: 28: pass, 107 states, 3.5 s; 29: pass, 107 states, 2.9 s
- `start_vs_crash` (5)
  - sync: 28: pass, 67 states, 2.2 s; 29: pass, 67 states, 2.5 s; 27: pass, 59 states, 3.1 s
  - async: 28: pass, 109 states, 3.1 s; 29: pass, 109 states, 2.8 s
- `term_sibling_crash` (5)
  - sync: 28: pass, 523 states, 2.7 s; 29: pass, 523 states, 3.2 s; 27: pass, 512 states, 4.0 s
  - async: 28: pass, 727 states, 4.1 s; 29: pass, 727 states, 3.6 s
- `term_strands_all` (5)
  - sync: 28: fails runs/2, 141 states, 4.0 s; 29: fails runs/2, 141 states, 4.8 s; 27: fails runs/2, 120 states, 5.4 s
  - async: 28: fails runs/2, 280 states, 6.0 s; 29: fails runs/2, 280 states, 5.1 s
- `term_strands_rest` (5)
  - sync: 28: fails runs/2, 141 states, 4.2 s; 29: fails runs/2, 141 states, 4.9 s; 27: fails runs/2, 120 states, 5.1 s
  - async: 28: fails runs/2, 280 states, 6.4 s; 29: fails runs/2, 280 states, 4.9 s
- `term_vs_crash` (5)
  - sync: 28: pass, 224 states, 2.5 s; 29: pass, 224 states, 3.1 s; 27: pass, 210 states, 3.2 s
  - async: 28: pass, 362 states, 3.6 s; 29: pass, 362 states, 3.6 s
- `term_vs_failing` (5)
  - sync: 28: pass, 86 states, 2.3 s; 29: pass, 86 states, 2.6 s; 27: pass, 75 states, 3.3 s
  - async: 28: pass, 138 states, 3.2 s; 29: pass, 138 states, 2.9 s
- `look_noproc` (6)
  - sync: 28: pass, 61 states, 2.2 s; 29: pass, 61 states, 2.6 s; 27: pass, 50 states, 3.5 s
  - async: 28: fails result_in/3, 148 states, 5.2 s; 29: fails result_in/3, 148 states, 5.2 s
- `look_pending` (6)
  - sync: 28: fails result_in/3, 197 states, 4.2 s; 29: fails result_in/3, 197 states, 4.8 s; 27: fails result_in/3, 189 states, 6.7 s
  - async: 28: fails result_in/3, 423 states, 5.8 s; 29: fails result_in/3, 423 states, 5.7 s
- `look_restarting` (6)
  - sync: 28: pass, 211 states, 2.4 s; 29: pass, 211 states, 2.9 s; 27: pass, 200 states, 4.5 s
  - async: 28: fails result_in/3, 368 states, 6.0 s; 29: fails result_in/3, 368 states, 5.6 s

## Mutants

Made from the source of OTP 28 and run there, sync. Each one has to be caught:
a counterexample, or an end that a `cover_finally:` asks for and no run
reaches.

- `within_one` (sync) with `limit_lower`: fails result_in/3, 107 states, 5.2 s
- `within_all` (sync) with `limit_lower`: fails result_in/3, 107 states, 5.8 s
- `within_rest` (sync) with `limit_lower`: fails result_in/3, 243 states, 5.7 s
- `exceeded_one` (sync) with `limit_higher`: fails result_in/3, 157 states, 6.3 s
- `exceeded_all` (sync) with `limit_higher`: fails result_in/3, 277 states, 6.4 s
- `exceeded_rest` (sync) with `limit_higher`: fails result_in/3, 549 states, 6.7 s
- `failed_starts_count` (sync) with `gives_up_on_failure`: fails result_in/3, 43 states, 5.7 s
- `failed_starts_exceed` (sync) with `failures_free`: fails result_in/3, 149 states, 5.6 s
- `crashes_apart` (sync) with `no_window`: fails result_in/3, 67 states, 5.4 s
- `leads_to_restart` (sync) with `end_ignored`: fails crashed/1 leads to recovered/1, 42 states, 7.6 s
- `eventually_gives_up` (sync) with `failures_free`: fails sup_ended/1, 107 states, 6.4 s
- `stop_order` (sync) with `stops_in_start_order`: fails exits_are/2, 408 states, 6.8 s
- `stop_slow` (sync) with `stops_in_start_order`: fails exits_are/2, 9457 states, 20.5 s
- `stop_slow` (sync) with `never_killed`: not covered: killed, 4882 states, 7.0 s
- `stop_stubborn` (sync) with `never_killed`: fails Deadlock, 256 states, 6.2 s
- `stop_infinity` (sync) with `infinity_is_short`: fails ended_with/3, 4038 states, 12.2 s
- `stop_vs_exit` (sync) with `no_monitor`: fails Deadlock, 4458 states, 12.1 s
- `stop_killed` (sync) with `unlinks_first`: fails live_workers/4, 1212 states, 8.0 s
- `parent_ends` (sync) with `no_stop`: fails live_workers/4, 34 states, 5.1 s
- `start_fails` (sync) with `start_failure_leaves`: fails live_workers/4, 21 states, 5.6 s
- `all_order` (sync) with `restarts_in_start_order`: fails exits_are/2, 307 states, 6.4 s
- `rest_order` (sync) with `restarts_in_start_order`: fails exits_are/2, 307 states, 7.0 s
- `all_two_deaths` (sync) with `only_itself`: fails result_in/3, 213 states, 5.9 s
- `rest_two_deaths_enough` (sync) with `only_itself`: fails in_order/1, 188 states, 5.8 s
- `all_death_while_restarting` (sync) with `only_itself`: fails in_order/1, 4228 states, 14.4 s
- `rest_death_while_restarting` (sync) with `only_itself`: fails in_order/1, 1346 states, 8.7 s
- `any_normal` (sync) with `never_auto`: fails result_in/3, 61 states, 5.6 s
- `any_temporary_crash` (sync) with `never_auto`: fails result_in/3, 61 states, 5.0 s
- `any_transient_crash` (sync) with `transient_not_restarted`: fails result_in/3, 100 states, 5.3 s
- `any_insignificant` (sync) with `insignificant_counts`: fails result_in/3, 100 states, 5.2 s
- `any_terminated` (sync) with `terminate_counts`: fails result_in/3, 67 states, 5.4 s
- `all_in_turn` (sync) with `all_is_any`: fails result_in/3, 259 states, 6.0 s
- `all_while_restarting` (sync) with `restarting_is_down`: fails result_in/3, 156 states, 5.5 s
- `any_vs_all_restart` (sync) with `never_auto`: not covered: ended, 215 states, 3.3 s
- `term_vs_crash` (sync) with `still_a_child`: fails terminated/2, 212 states, 5.6 s
- `term_vs_failing` (sync) with `still_a_child`: fails terminated/2, 83 states, 5.2 s
- `restart_vs_crash` (sync) with `restart_anyway`: fails live_workers/4, 50 states, 5.3 s
- `delete_vs_crash` (sync) with `delete_anyway`: fails result_in/3, 59 states, 5.3 s
- `start_vs_crash` (sync) with `start_anyway`: fails live_workers/4, 52 states, 5.0 s
- `delete_vs_restart` (sync) with `delete_anyway`: fails pair_in/2, 97 states, 5.2 s
- `restart_twice` (sync) with `restart_anyway`: fails live_workers/4, 86 states, 5.7 s
- `term_sibling_crash` (sync) with `only_itself`: not covered: back, 424 states, 3.6 s
- `look_restarting` (sync) with `shown_undefined`: fails result_in/3, 209 states, 5.4 s
- `look_noproc` (sync) with `ended_kept`: fails result_in/3, 57 states, 5.3 s

Copies that are no mutants, but repairs:

- `crashes_rounded` (sync) with `fixed_window`: pass, 73 states, 3.2 s
- `all_while_pending` (sync) with `fixed_pending`: pass, 429 states, 3.7 s
- `term_strands_all` (sync) with `fixed_pending`: pass, 186 states, 3.3 s
- `term_strands_rest` (sync) with `fixed_pending`: pass, 174 states, 3.5 s
- `delete_pending` (sync) with `fixed_pending`: pass, 166 states, 3.5 s
- `restart_pending` (sync) with `fixed_pending`: pass, 166 states, 3.3 s
- `look_pending` (sync) with `fixed_pending`: pass, 198 states, 3.4 s
