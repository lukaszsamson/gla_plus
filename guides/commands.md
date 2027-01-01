# Commands and environment

Every mix task GLA+ adds, with its switches, and the environment
variables it reads. `mix help gla.check` (and so on) prints the longer
text of each task.

## Checking

### `mix gla.check`

    mix gla.check SCENARIO.exs [SCENARIO.exs ...] [options]

| Switch | What it does |
|---|---|
| `--replay` | For a counterexample, also write `replay.exs` into the run directory ([replay](what_a_result_means.md#a-counterexample)). |
| `--exhaustive` | A pass counts only if every state within the bounds was explored; otherwise the status is 2. |
| `--timeout SECONDS` | Positive integer seconds per TLC search. |
| `--workers N` | A positive worker count or `auto` for one thread per core. |
| `--random RUNS` | Random search instead of an exhaustive one; with `--depth D` (default 100) and `--seed S`. |
| `--shorter` | For a random counterexample, look for a [shorter one](what_a_result_means.md#looking-for-a-shorter-random-counterexample). |
| `--explain` | Suggest what to try after a check that stopped early or left something unexplored. |
| `--diagnose`, `--diagnose-html` | Show what the last step of a counterexample [depends on](what_a_result_means.md#following-a-step-back-to-its-source). |
| `--export-test PATH_test.exs` | Write the counterexample as an [ExUnit test](what_a_result_means.md#keeping-a-counterexample-as-a-regression-test). One scenario. |
| `--cache` | [Reuse the output](what_a_result_means.md#reusing-an-exhaustive-pass) of an identical exhaustive pass. |

Exit status: 0 every scenario passed; 1 a counterexample; 2 no
counterexample, but not a pass (`UNSUPPORTED`, `INCONCLUSIVE`, `NO
VIOLATION FOUND`, `NOT COVERED`); 3 the check could not be run (wrong
options, a project that does not compile, no such scenario file).
`mix gla.check` writes `manifest.json` into the run directory: the
result, the bounds, the assumptions, digests of the inputs and the
toolchain.

### `mix gla.replay`

    mix gla.replay REPLAY.exs [--timeout SECONDS]

Runs a script written by `mix gla.check --replay`, with a deadline.
Exit status: 0 the script's last line is `REPRODUCED` or `OUTCOME
MATCHED`, or one of them `WITH DELAYED MESSAGES`; 1 `NOT REPRODUCED`; 2 the script ended with status 0 and no
verdict; 4 it failed; 124 the deadline passed. The script can also be
run directly with `elixir`.

## Looking at a scenario

| Command | What it shows |
|---|---|
| `mix gla.coverage SCENARIO.exs [...] [--workers N]` | Which clauses and branches the [scenarios reach](what_a_result_means.md#which-branches-did-the-model-reach). Status 0 for complete coverage data, 2 for incomplete data and 3 for a command error. |
| `mix gla.compare BEFORE.exs AFTER.exs` | What differs between two checks: verdict, trace, states, coverage. Status 0 same, 1 different, 2 unsupported or inconclusive, 3 could not run. |
| `mix gla.bench SCENARIO.exs [--repeat N]` | Times of repeated checks (3 by default). |
| `mix gla.profile SCENARIO.exs` | Where one check spends its time, with the same status as `gla.check`. [Summarize recorded runs](what_a_result_means.md#timing-and-comparing-checks) with `mix gla.profile --suite PHASES.tsv ...`. |
| `mix gla.diff SCENARIO.exs [--trials N] [--timeout S] [--exits \| --mailboxes \| --resources]` | Compare [sampled client outcomes](what_a_result_means.md#sampling-real-client-returns-and-exits) with the model. Status 0 for agreement, 1 for a difference, 2 for an incomplete comparison and 3 for a command error. |
| `mix gla.diff --options TARGET` / `--arguments TARGET` `[--case N] [--timeout S]` | Generated option lists or arguments of a [built-in function](what_a_result_means.md#checking-arguments-and-option-lists), model against BEAM. `list` as the target prints the targets, `all` runs every one. |

## Looking at code

These three do not check anything.

| Command | What it shows |
|---|---|
| `mix gla.core FILE.ex` | The Core Erlang that GLA+ reads from a source file. |
| `mix gla.survey name=path/to/ebin ...` | How many behaviour callbacks of compiled applications the compiler could translate. `GLA_SURVEY_DEPTH=app` follows calls through the application; `GLA_SURVEY_DETAIL=1` lists every callback. |
| `mix gla.census name=path/to/ebin ...` | The same count for more kinds of processes, and what stands in the way. `GLA_CENSUS_DEPTH=deep`, `GLA_CENSUS_ONLY=app1,app2`, `GLA_CENSUS_APPS=1`, `GLA_CENSUS_DETAIL=8`. |

## Environment variables

| Variable | Meaning |
|---|---|
| `GLA_JAVA` | The `java` to use (version 11 or newer). Without it: Homebrew's OpenJDK, then `JAVA_HOME`, then `java` on the path. |
| `GLA_JAVA_OPTS` | More options for the JVM, for example `-Xmx8g`. |
| `GLA_TLA2TOOLS` | A `tla2tools.jar` of your own instead of the pinned one. It is not verified. |
| `GLA_NODE_STEPS` | `1` or `0` turns `node_steps: :together` on or off for every scenario ([distributed scenarios](distributed_scenarios.md)). |
| `GLA_SHARE_TLC` | `1`: [share one model between searches](what_a_result_means.md#sharing-one-model-between-searches). Experimental. |
| `GLA_FAST_FP` | `1`: [reuse fingerprints](what_a_result_means.md#reusing-fingerprints-in-a-long-search) in a long search. Experimental. |
| `GLA_TIMING`, `GLA_STATES` | File paths; every check appends a line of times, or of state counts. |
| `GLA_PHASES` | An absolute file path; every run of TLC appends a line, read by `mix gla.profile --suite`. |

Runs are written under `_gla/` in the directory you run from; add it to
`.gitignore`.
