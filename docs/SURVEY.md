# Coverage survey on real code

How much of real OTP code could the compiler translate today, and what is
missing? Run with `mix gla.survey name=path/to/ebin ...` (`GlaPlus.Survey`).

Surveyed, at the commits cloned on 2026-11-24:

| Project | Commit | Behaviour modules |
|---|---|---|
| elixir-ecto/db_connection | ee295a7 | 5 GenServer, 1 gen_statem |
| elixir-ecto/postgrex | 1927674 | 3 GenServer, 2 gen_statem |
| phoenixframework/phoenix_pubsub | 79d97f0 | 3 GenServer |
| dashbitco/nimble_pool | a252569 | 1 GenServer |
| Elixir standard library (1.21.0-dev) | | 7 GenServer |

> **Rerun on 2026-11-25** (after step 11: lifecycle, timers, receive): 12 of
> the 47 callbacks translate as they are, against 1 in the original run
> below (db_connection 3, postgrex 8, phoenix_pubsub 1, nimble_pool 0).
> With stubs for the environment the count would be 26. The survey does not
> know about stubs or about calls through a callback module, so it
> undercounts what a scenario can run. Most frequent remaining needs:
> binaries and strings (18 callbacks), dynamic calls (13), `try` (12),
> `:queue` and other Erlang data structures (11), gen_statem and other OTP
> calls (10), the process dictionary (7). Effects inside closures that are
> not written at a loop call are still unsupported and not detected here.
> The tables below are the original run.

## Method and its limits

For each callback (`init`, `handle_call`, `handle_cast`, `handle_info`,
`handle_continue`, `terminate`, `handle_event`) the survey walks the Core
Erlang of the callback and of the functions it calls **in the same module**,
and records every construct or call the compiler does not handle. A call into
another module of the same application is counted as a place for a stub. A
second run follows calls through the whole application instead.

- It is static and all-or-nothing per callback: one unsupported site anywhere
  marks the callback, whether or not a scenario would reach it. A model
  checking run only fails on sites it reaches.
- "Binaries and strings" is over-counted: any string literal (a log or error
  message) counts, although an opaque string value is cheap to support and
  binary pattern matching is not.
- gen_statem callbacks are surveyed for their code, but the kernel has no
  gen_statem loop at all yet.
- Only the callback side is surveyed, not client API functions.

## Result, four projects, module-local depth

```
Compiling 1 file (.ex)
Projects
  db_connection   5 GenServer + 1 gen_statem modules, 19 callbacks, 1 translatable today
  postgrex        3 GenServer + 2 gen_statem modules, 16 callbacks, 0 translatable today
  phoenix_pubsub  3 GenServer + 0 gen_statem modules, 7 callbacks, 0 translatable today
  nimble_pool     1 GenServer + 0 gen_statem modules, 5 callbacks, 0 translatable today

LANGUAGE (translate more constructs): 29 of 47 callbacks need something here
    24  51%  closures (fn, &, and calling them)
    19  40%  binaries and strings
    13  28%  dynamic calls (computed module, apply, function_exported?)
    12  26%  try / rescue / catch / after, raise
     9  19%  recursion
     1   2%  floats

PURE LIBRARY CODE (translate or provide operators): 34 of 47 callbacks need something here
    26  55%  Map / Keyword / MapSet / Access
    14  30%  Enum / List / :lists
    11  23%  Erlang data structures (:queue, :gb_trees, :sets)
    11  23%  Kernel / Integer / Atom helpers
     9  19%  more pure :erlang BIFs (++, --, min, max, is_*, rem, setelement, ...)

RUNTIME EFFECTS (the kernel has to model them): 38 of 47 callbacks need something here
    30  64%  monitors, links, exit signals, spawn, process flags
    12  26%  ETS
    10  21%  other OTP calls (start/stop, Supervisor, Task, Agent, gen_statem, proc_lib)
     9  19%  timers (send_after, start_timer, cancel)
     7  15%  process dictionary
     2   4%  make_ref
     1   2%  Registry / pg / global
     1   2%  receive (raw selective receive)

ENVIRONMENT (declare a stub): 31 of 47 callbacks need something here
    21  45%  call into another module of the same application
    16  34%  logging, telemetry, IO, inspection of code
    12  26%  other libraries
    10  21%  system: time, random, application env, OS
     7  15%  clock, unique integers, hashing

Callbacks translatable as work is added, in one plausible order
     1   2%  today
     2   4%  + pure library code (Map, Keyword, Enum, lists, :queue, BIFs)
     3   6%  + closures, recursion, comprehensions
     3   6%  + try / raise, dynamic calls, floats
     4   9%  + binaries and strings
     9  19%  + stubs for the environment
    23  49%  + monitors, links, exits, spawn, timers, make_ref
    36  77%  + ETS and process dictionary
    47 100%  + remaining OTP calls, raw receive, Registry

```

## Whole-application depth (same four projects)

```
LANGUAGE (translate more constructs): 35 of 47 callbacks need something here
    27  57%  closures (fn, &, and calling them)
    22  47%  binaries and strings
    22  47%  dynamic calls (computed module, apply, function_exported?)
    22  47%  try / rescue / catch / after, raise
    12  26%  recursion
     4   9%  call to a function with no Core Erlang (label^0/0)
     4   9%  comprehensions / local loops (letrec)
     4   9%  primop raw_raise
     1   2%  floats

PURE LIBRARY CODE (translate or provide operators): 35 of 47 callbacks need something here
    27  57%  Map / Keyword / MapSet / Access
    20  43%  Enum / List / :lists
    19  40%  Kernel / Integer / Atom helpers
    17  36%  more pure :erlang BIFs (++, --, min, max, is_*, rem, setelement, ...)
    11  23%  Erlang data structures (:queue, :gb_trees, :sets)

RUNTIME EFFECTS (the kernel has to model them): 41 of 47 callbacks need something here
    33  70%  monitors, links, exit signals, spawn, process flags
    24  51%  ETS
    16  34%  other OTP calls (start/stop, Supervisor, Task, Agent, gen_statem, proc_lib)
    10  21%  timers (send_after, start_timer, cancel)
     9  19%  Registry / pg / global
     8  17%  process dictionary
     7  15%  receive (raw selective receive)
     2   4%  make_ref

ENVIRONMENT (declare a stub): 25 of 47 callbacks need something here
    18  38%  system: time, random, application env, OS
    16  34%  logging, telemetry, IO, inspection of code
    12  26%  other libraries
    10  21%  clock, unique integers, hashing
     4   9%  sockets, ports, files

Callbacks translatable as work is added, in one plausible order
     1   2%  today
     2   4%  + pure library code (Map, Keyword, Enum, lists, :queue, BIFs)
     3   6%  + closures, recursion, comprehensions
     3   6%  + try / raise, dynamic calls, floats
     4   9%  + binaries and strings
     6  13%  + stubs for the environment
    15  32%  + monitors, links, exits, spawn, timers, make_ref
    25  53%  + ETS and process dictionary
    47 100%  + remaining OTP calls, raw receive, Registry
```

## Elixir standard library, module-local depth

```
Projects
  elixir_stdlib   7 GenServer + 0 gen_statem modules, 31 callbacks, 9 translatable today

Callbacks translatable as work is added, in one plausible order
     9  29%  today
    10  32%  + pure library code (Map, Keyword, Enum, lists, :queue, BIFs)
    10  32%  + closures, recursion, comprehensions
    12  39%  + try / raise, dynamic calls, floats
    12  39%  + binaries and strings
    19  61%  + stubs for the environment
    23  74%  + monitors, links, exits, spawn, timers, make_ref
    29  94%  + ETS and process dictionary
    31 100%  + remaining OTP calls, raw receive, Registry

```

## Reading

1. One of 47 real callbacks is translatable today. Every fixture so far was
   written to fit the subset.
2. No single feature unlocks much. Most callbacks need something from three
   or four groups at once: finishing the language and pure library code
   alone moves the count from 1 to 4.
3. Runtime effects are the largest group, and inside it **monitors, links,
   exit signals and process flags (64% of callbacks)** are far more common
   than ETS (26%), timers (19%) or the process dictionary (15%).
4. Stubs matter early: 45% of callbacks call into another module of their
   application, 34% log or emit telemetry.
5. In the order shown, the count goes 4 → 9 with stubs, → 23 with monitors,
   links, exits and timers, → 36 with ETS and the process dictionary.
6. The connection processes in db_connection and postgrex are gen_statem.
7. Dynamic calls (28%) are mostly callback modules held in state
   (`mod.handle_x(...)`): the scenario has to say which module that is.

Per-callback detail: rerun with `GLA_SURVEY_DETAIL=1`.
