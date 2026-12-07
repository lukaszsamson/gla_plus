# Step 35: review round 8, a first run that works, two Elixir versions, generated programs

Two reviews of `1960a66` (GPT, Gemini). The plan they led to is section
19 of `docs/design/HLD_DRAFT_MERGED.txt`.

## The findings, each run on the BEAM first

| Claim | BEAM | Model before | Held |
|---|---|---|---|
| a lazy input that raises at its third element, one result taken (GPT) | `[ok: 1]` | a crash: the whole input was evaluated first | yes |
| `max_concurrency: 0` (GPT, Gemini) | `ArgumentError` | `[]` | yes |
| a task that never answers, `timeout: 10` (GPT) | the caller exits with `{:timeout, _}` | `Deadlock` | yes |
| a caller that traps exits is killed while its task runs (Gemini) | the task dies | the task went on | yes |
| `Task.Supervisor.async_stream`, `async_stream_nolink` (Gemini) | work | unsupported | yes |
| a message through an alias, sent by a server before its reply; the alias ends after the call (Gemini) | always received | received or lost | yes |
| `ex_doc` missing, `perl` and `curl` needed, the jar per project (Gemini) | | | yes |

The five about streams had one cause: a model written from the
documentation. `GlaPlus.Models.TaskStream` now follows Elixir's
`Task.Supervised.stream/7` statement by statement: the process between
the caller and the tasks, which starts them, is linked to them, monitors
the caller and holds the timers; the input taken one element at a time;
`timeout`, `on_timeout`, `ordered`, `zip_input_on_exit`; the tasks are
Elixir's own code. (Elixir's function itself did not translate within
the time limit: as a function value, a stream can be any closure of the
scenario with two arguments, and the compiler tried them all.) Without a
clock, a finite timeout is `inconclusive` and says that a timer was
pending; it is not a deadlock.

The alias: what is in a mailbox whenever its process goes on from a
wait (a call's reply, a start's answer, a receive's timeout, a
server's or a state machine's next message) has been seen, as on the
BEAM, which takes in a process's signals before it looks for a match.
Before, only a plain `receive` did that.

Tests: `test/step58_review8_test.exs` (12), `test/step57_async_stream_test.exs` (11).

## A first run on a new machine failed

The file at TLC's `v1.8.0` release is built again every night. The
digest pinned on 24 November could not be downloaded on the 28th; the
check refused what it got, correctly, and so nobody without the old
file could run anything. Pinned now: `v1.7.4`, whose file does not
change (`936a2620…`). TLC 1.7 does not know `-noGenerateSpecTE`; the
option is passed only to a TLC that lists it.

Also: TLC runs in a port and is killed by its process id after the
timeout (no `perl`); the jar comes with `httpc` and the system's
certificates (no `curl`) into the user's cache directory, one for all
projects; every run has its own temporary directory, because TLC 1.7
unpacks its standard modules into the JVM's and removes them at its
end, and two runs at the same time took each other's files away
("Cannot find source file for module Naturals").

## Elixir and OTP versions

| | Tests | Result |
|---|---|---|
| Elixir 1.21-dev, OTP 28, TLC 1.7.4 | default suite; slow suite | 696 of 696; 15 of 15 (commit b6e326f) |
| Elixir 1.20.5, OTP 28.5 | default suite | 694 of 694 (commit 8548779, before the two tests of the protocol generator were added) |
| Elixir 1.20.4, OTP 29.1 | 8 files, 127 tests | 126; the one was two TLC runs sharing a temporary directory (fixed above) |

What 1.20.5 found (93 of 95 on its first run):

- The start of a supervisor under a supervisor was taken for a function
  without effects: `Supervisor` was not among the modules whose effects
  are looked at, and with 1.20's code that mattered.
- A stream's task is told of its start by the monitor process in 1.21
  and not in 1.20. The model does what the Elixir it is compiled with
  does.

`mix.exs` asks for `~> 1.20`. Elixir 1.21-dev on OTP 29 was not run
(the development build here is compiled with OTP 28), and 1.20.5 on OTP
29 is not installed here: 1.20.4 was used.

## Generated programs (`GlaPlus.Fuzz`)

Two generators; both make programs with one result on the BEAM, so the
model must have exactly that one.

**Calls of library functions** (about 340 templates: Kernel, Enum,
List, Map, Keyword, Tuple, MapSet, Integer, String, `:lists`, `:maps`,
`:erlang`, pattern matching) with small generated arguments. An
exception is a value too. The long run: 1,500 statements in 31 minutes,
1,402 the same, 97 unsupported, 1 different.

**Protocols between two or three processes**
(`GlaPlus.Fuzz.Proc`, 18 templates): a monitor or a link and the way
the other ends, an exit signal and whether it is trapped, an alias and
when it ends, a name, an ETS table and who may use it, a GenServer and
how it stops, a task. Every interaction is awaited.

What they found, each kept in `test/step60_fuzz_test.exs`:

| Program | BEAM | Model before |
|---|---|---|
| `rescue` after `Map.fetch!/2`, `%{m \| a: 1}`, `:maps.get/2` | `KeyError` | `ErlangError` |
| `rescue` after `:maps.keys("x")` | `BadMapError` | `ErlangError` |
| `rescue` after a failed `=`, `case`, `with`, `cond` | `MatchError`, `CaseClauseError`, `WithClauseError`, `CondClauseError` | `ErlangError` |
| `rescue` after a call with no matching clause | `FunctionClauseError` | `ErlangError` |
| `rescue` after `f.()` of what is no function, or with the wrong number of arguments | `BadFunctionError`, `BadArityError` | `ErlangError` |
| `catch :error, {:badmatch, v}` | matches | did not: the reason was the atom `badmatch` |
| `:erlang.list_to_binary("ab")` | `ArgumentError` | `"ab"` |
| `:lists.reverse(-2)` | `FunctionClauseError` | `ArgumentError` |
| `inspect(%{a: 5})`, `inspect([a: 1])`, `inspect([97, 98])`, `inspect("a\"b")` | `%{a: 5}`, `[a: 1]`, `~c"ab"`, `"a\"b"` | `%{:a => 5}`, `[{:a, 1}]`, `[97, 98]`, `"a"b"` |

| `catch :error, r` around a second `Process.register/2` | an `ArgumentError` struct | `:badarg` |

The generator of protocols found the last row only; its 70 distinct
programs of the last run (seed 3) all have the BEAM's one outcome in
the model. It found two mistakes of its own templates on the way (a
process waiting for a message that cannot come), which the BEAM side
now reports instead of waiting.

The first rows are one bug with a wide reach: every `rescue` that names
an exception other than `ArgumentError` and `ArithmeticError` took the
wrong branch. The hand-written tests had `rescue` clauses, and they
named those two.

A test from step 1 had the old exit reasons written into it
(`{:badmatch, []}`) and was corrected.

Not fixed, and written down:

- Maps with two atom keys: the BEAM enumerates them in the order the
  atoms were made (`false` before `:b`), the model alphabetically. The
  generator keeps to one atom key; the guide says so.
- `Process.demonitor(ref, [:flush, :info])` for a monitor of a process
  that was already gone: `true` on the BEAM (the `DOWN` message was not
  in the mailbox yet), `false` in the model (it was, and was flushed).
- `String.to_existing_atom/1` for an atom the scenario's code does not
  contain is an `ArgumentError` in the model, by an earlier decision;
  on the BEAM the atom may exist.

New on the way: `insert_element/3`, `make_tuple/2`, `append_element/2`,
`xor/2`, `binary:copy/2`; `Integer`, `Atom` and `:sets` from their
source; for text in which a grapheme is a byte (ASCII without a
carriage return), `String.at/2`, `first/1`, `last/1`, `slice/3`,
`reverse/1`, `split_at/2`, `capitalize/1`, `pad_leading/2,3`,
`pad_trailing/2,3`; `String.split/3` with `trim:` or `parts:`;
`replace_prefix/3`, `replace_suffix/3`.

## The replay shows what the property is about; `--exhaustive`

The example's replay printed `:ok` for both clients and `NO VERDICT`:
both clients return `:ok` in the repaired program too. The script now
prints the state of every server that is alive, an expectation can name
one (`counter: {:state, 1}`), and a scenario carries its own
(`replay:`). The example ends with `counter: state 1` and `REPRODUCED`.

`mix gla.check --exhaustive`: a pass that is not exhaustive exits with
2. `test/step59_cli_test.exs` is the first test of the task itself.

finch is a dependency of the tests; its six tests no longer pass by
doing nothing where a local build is missing.

## db_connection: connections are started again after their pool has died

The second outcome of step 32's pool-death scenario, as a script on the
library (`docs/upstream_repro/db_connection/reconnects_after_pool_death.exs`)
and an issue draft. With the watcher suspended while the pool is killed,
three runs of three: the connection process stops with
`{:shutdown, :no_more_pool}`, is started again and calls `connect/1`
again, three times, until its supervisor gives up. With nothing forced,
no reconnect in 20 runs of 20.

## Types, dialyzer, warnings

`GlaPlus.Check.t`, `GlaPlus.Scenario.t`, specs for `Check`, `Scenario`,
`Replay`, `Model`, `Loader`, `TLC`. `mix dialyzer` passes with 33
reports ignored in `.dialyzer_ignore.exs`, each with its reason (30 are
MapSet's opaqueness); it found one wrong spec. No compilation warnings
in `lib` or the tests. `mix docs` builds.

## The census, with both of its readings

| | entry points | whole modules |
|---|---|---|
| 35 infrastructure applications, a module with the rest of its application stubbed | 459 of 489 (93.9%) | 109 of 129 (84.5%) |
| the same, calls followed through the application | 370 of 489 (75.7%) | 80 of 129 (62.0%) |
| all 145, a module with the rest stubbed | 953 of 1,055 (90.3%) | 276 of 345 (80.0%) |
| all 145, calls followed | 738 of 1,055 (70.0%) | 180 of 345 (52.2%) |

Only the first line was quoted until now. What blocks the modules of
the third, with the calls behind each, is in section 19 of the design
document: String, Regex and URI (25 modules, 19 of them blocked by
nothing else), an effect in a closure handed to a library function
(20, 11), floats (14, 9), `group_leader` (9, 4).


## Verification

- Default suite, Elixir 1.21-dev, OTP 28, TLC 1.7.4, commit b6e326f:
  696 passed, 15 excluded, 1,753 s. Slow suite on the same commit: 15
  passed, 1,879 s.
- Default suite, Elixir 1.20.5, OTP 28.5, commit 8548779: 694 passed.
  The later commit was not run again under 1.20.5.
- Elixir 1.20.4, OTP 29.1: 8 test files only, 126 of 127; the cause of
  the one failure is fixed, the files were not run again on OTP 29.
- Generated statements against the BEAM, one long run: 1,500
  statements, 1,402 the same, 97 unsupported, 1 different (`inspect`,
  fixed). Generated protocols, seed 3: 70 distinct, all the same.
- `mix dialyzer` passes with 33 reports ignored, each with its reason
  in `.dialyzer_ignore.exs`. `mix compile` and `mix docs` give no
  warnings.
- `mix hex.build` builds. A new project with the unpacked package as
  its only dependency ran the counter example: the repaired scenario
  passes with `--exhaustive`, `lost_update.exs` gives the
  counterexample, and its replay on the BEAM prints `counter: state 1`
  and `REPRODUCED`.

Known and not fixed: the order in which a map with atom keys is
enumerated; `Process.demonitor(ref, [:flush, :info])` for a monitor of
a process that is already dead (the BEAM answers true, the model
false); `String.to_existing_atom/1` for an atom the scenario's code
does not contain.
