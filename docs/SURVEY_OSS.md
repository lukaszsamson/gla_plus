# Census of process code in open-source projects: what 80% needs

Run on 2026-11-25 over every compiled application found in three local
directories of checkouts and their dependencies, plus Elixir's own `elixir`
and `logger`: **144 applications, 4,176 modules** (test support excluded).

    mix gla.census name=path/to/ebin ...        # GlaPlus.Census
    GLA_CENSUS_ONLY=app1,app2  GLA_CENSUS_DEPTH=deep  GLA_CENSUS_DETAIL=8

## What was counted

An **entry point** is a behaviour callback that runs in a process holding
state, or a function with a bare `receive` (a module with two kinds
appears in two rows; gen_statem figures are from the corrected rerun):

| Kind | Modules | Entry points | Found by |
|---|---|---|---|
| GenServer | 154 | 501 | `GenServer`, `:gen_server` |
| LiveView, LiveComponent, Kino.JS.Live | 93 | 239 | behaviour (190 of them are Livebook's) |
| bare `receive` | 98 | 186 | a function with a receive that no callback reaches |
| DBConnection, Postgrex connections | 6 | 77 | behaviour |
| connection handlers | 16 | 68 | `ThousandIsland.Handler`, `WebSock`, `:cowboy_stream`, `:ranch_protocol` |
| supervisors | 43 | 43 | `Supervisor`, `DynamicSupervisor`, `:supervisor` |
| gen_event | 4 | 18 | |
| socket transports, channels, trackers | 8 | 34 | Phoenix behaviours |
| gen_statem | 5 | 15 | `handle_event/4`, or the state functions in that mode |
| NimblePool | 1 | 10 | |

Across all modules, 169 use `Task`, 84 ETS, 45 `spawn`, 36
`persistent_term`, 28 Registry / pg / global, 26 `Phoenix.PubSub`, 10
`Agent`.

For each entry point the census walks its Core Erlang and that of the
functions it calls in the same module, and records every construct or call
the compiler does not handle, with the exact call. A call into another
module of the application is counted as a place for a stub (the `deep`
option follows it instead). Two structural limits of the compiler are
detected as well: an effect inside a recursive function, and an effect
inside a closure that is not the body of a loop call.

Supervisors are counted but left out of the percentages below: they need a
model of supervision, not translation of `init/1`.

## Where things stand

Three measures, because "80% of servers" can mean any of them. The third
is the one that matters and the census cannot produce it.

| | All 144 applications | Infrastructure only |
|---|---|---|
| Entry points (without supervisors) | 1,148 | 582 |
| ... that translate as they are | 223 (19%) | 140 (24%) |
| ... with the environment stubbed | 507 (44%) | 244 (42%) |
| ... the same, following calls through the application | 409 (36%) | 206 (35%) |
| Modules with an entry point | 370 | 154 |
| ... whose every entry point translates, environment stubbed | 63 (17%) | 24 (16%) |
| Process protocols checked end to end with a property | 1 (Tracker) | 1 |

"Infrastructure" is the 35 applications where a concurrency error costs
data or availability: db_connection, postgrex, myxql, tds, exqlite, ecto,
ecto_sql, phoenix, phoenix_pubsub, phoenix_live_view, finch, mint,
nimble_pool, oban, bandit, thousand_island, cowboy, ranch, plug, hackney,
req, telemetry, dns_cluster, elli, mochiweb, absinthe, Elixir's `elixir`
and `logger`, and their small companions. The rest is applications
(livebook, kino, nx) and tooling (credo, ex_doc, dialyxir, benchee).
The grouping is a judgement, not a measurement.

`docs/SURVEY_OSS_APPS.txt` lists every application with its version.

## A backlog for 80% of entry points

The smallest set of feature groups found that brings the infrastructure
entry points to 80% is 17 of the 34 that block anything. **Read it as a
backlog, not as a forecast**: a group is credited as a whole once chosen
(strings that are only log messages earn the credit of all binary
construction), effort is not priced, and a stub for logging and a stub
for an ETS ownership handoff count the same although the second can
assume away the property being checked.

| Cumulative | Feature group | Blocks | Most frequent exact sites |
|---|---|---|---|
| 46% | effects in a recursive function | 122 (21%) | 78 receive loops, 60 other loops |
| 48% | binary construction, interpolation, `inspect` | 129 (22%) | `<<>>` (107), `to_string/1` (81), `inspect/1` (69) |
| 49% | more pure `:erlang` BIFs | 77 (13%) | `setelement/3` (55), `rem/2` (7), `is_record/3` (5) |
| 52% | dynamic calls | 54 (9%) | `apply/3` (37), `function_exported?/3` (21) |
| 54% | binary BIFs | 72 (12%) | `iolist_to_binary/1` (38), `byte_size/1` (35), `binary_to_atom/1` (19) |
| 57% | `try` / `rescue` / `catch` / `after` | 107 (18%) | `try` (104), re-raise (67) |
| 59% | `raise` that ends the process | 62 (11%) | `RuntimeError` (40), `:erlang.error/3` (28) |
| 61% | effects in a closure outside a loop call | 57 (10%) | a send, call or runtime operation (49), a receive (13) |
| 64% | more of `Enum` / `:lists` | 70 (12%) | `map_reduce/3`, `chunk_every/2`, `max/1`, `drop/2`, `find/3` |
| 66% | `:queue`, `:dict` | 28 (5%) | `:queue.in/2`, `out/1`, `new/0` |
| 68% | binary pattern matching | 57 (10%) | |
| 70% | `String`, `:binary` functions | 38 (7%) | `replace/3`, `split/2`, `:binary.copy/1` |
| 72% | process information and housekeeping | 29 (5%) | `Process.info/2`, `garbage_collect`, `group_leader/0` |
| 75% | process dictionary | 34 (6%) | `:erlang.put/2`, `Process.get/2` |
| 77% | `:proc_lib`, `:sys` | 20 (3%) | `:sys.handle_system_msg/6` (11), `:proc_lib.hibernate/3` (9) |
| 79% | `Integer.parse/1`, `struct!/2` | 16 (3%) | |
| 80% | more ETS operations | 19 (3%) | `lookup_element/3` (7), `match/2`, `match_delete/2` |

What the same set does on the other measures:

- **Whole modules: 92 of 154 (60%)**, not 80%. Following calls through
  the application: 96 (62%).
- **Per application**, the mean is 77% of entry points and 60% of whole
  modules. It ranges from every module (tds, myxql, exqlite, req,
  thousand_island, plug_cowboy) to none (finch, nimble_pool, logger,
  telemetry, dns_cluster). bandit 8 of 9, postgrex 6 of 7, oban 11 of 15,
  phoenix 7 of 13, db_connection 4 of 9, ranch 2 of 5, phoenix_pubsub 1
  of 3.
- **By kind**: GenServer 207 of 265 entry points, bare receive 90 of 126,
  DBConnection 73 of 77, handlers 59 of 63, gen_statem 7 of 13.

Over all 144 applications 16 groups reach 82% of entry points and 69% of
whole modules, led by binary construction (mostly LiveView code), binary
matching, effects in recursive functions and `Enum`. Following calls
through the application, 24 groups are needed.

## Rerun after steps 13 and 14

With `try`, strings as values, library code translated from its own
source, local loops, more BIFs and more ETS operations in the compiler
(same applications, module depth, environment stubbed):

| | All 144 applications | Infrastructure |
|---|---|---|
| Entry points that translate | 507 → 643 (44% → 56%) | 244 → 304 (42% → 52%) |
| Whole modules | 63 → 100 (17% → 27%) | 24 → 36 (16% → 23%) |

What now blocks most infrastructure entry points: effects in a recursive
function (120, 21%), binary BIFs that need bytes (61), effects in a
closure outside a loop (60), binary pattern matching (57), dynamic calls
(54), `String` functions (38), the process dictionary (34), `try` around
code with effects (31). The first, third and eighth are one piece of work
(the frame stack, roadmap M4).

The tables above this section are the run before these steps.

## What the percentages do not show

Three needs do not appear as blocked entry points, because the code
translates and the behaviour is missing in the kernel:

- **`terminate/2`** is defined by 42 of the 75 infrastructure GenServer
  modules (59 of 154 overall) and is never called by the model.
- **`handle_continue/2`** is defined by 13 of 75 (28 of 154); a callback
  returning `{:continue, _}`, a timeout or `:hibernate` stops the run as
  unsupported.
- **Processes started during a run.** Only 19 infrastructure entry points
  call `spawn` and 9 call `Task`, but the 34 supervisors, every pool and
  every connection acceptor exist to start and restart processes, and
  restart behaviour cannot be checked without them.

Shared state is similar: 52 infrastructure modules use ETS and 18 use
Registry, pg or global, mostly from client functions that this census does
not walk (it starts from callbacks).

## Order of work

The order is in the roadmap (`docs/design/HLD_DRAFT_MERGED.txt`, section 9). It is
driven by a target protocol taken through the checker (next: the checkout
protocol of db_connection), and uses this census to choose between
features of similar cost. Priced for that target with
`GlaPlus.Survey.price`: `try` (7 sites), `:queue`, a table handed between
processes (`:ets.give_away/3`, heir), timer options, strings built for
messages, and no effect in a recursive function, which is why that group
is not first in the roadmap although it is first here.

## Limits of this census

- Static and all-or-nothing per entry point: one unsupported site anywhere
  marks it, reachable in a scenario or not.
- "With the environment stubbed" assumes a stub for logging, telemetry,
  time, sockets and files, for calls into other libraries, and for calls
  into other modules of the same application (44% of infrastructure entry
  points have one). In a scenario those modules are either included, which
  moves the count towards the whole-application figures, or stubbed by
  hand, and a stub can remove the behaviour a property is about.
- It starts from callbacks and receive functions. **Client API functions
  that run in the caller are not walked**, and that is where shared ETS,
  Registry lookups and `try` around a call live. Shared state is more
  important than its 3% here suggests.
- A call through a module held in a variable (`state.mod.handle(...)`) is
  counted as supported, because the compiler resolves it among the
  scenario's modules, and listed per entry point as "a callback module the
  scenario has to supply". The callback's own code is not followed, so a
  generic shell (DBConnection, NimblePool, a handler) looks more
  translatable than a scenario with a concrete callback module will be.
- Code that only builds a log message is dropped where the compiler drops
  it (the branch behind `Logger.__should_log__/2`): 9 of 138 binary sites
  in the infrastructure set. Messages built in a closure handed to a
  logging helper are still counted, although a run never evaluates them.
- gen_statem: state functions are found when `callback_mode/0` is a
  constant; a module using state enter calls is marked (6 entry points).
- An entry point is not a server: a one-line `init/1`, a LiveComponent
  callback and a `receive` in a client helper each count once.
- It says nothing about state-space size or about which properties can be
  stated.
- The set is what was checked out locally. gen_stage, broadway, horde,
  cachex, redix, libcluster, poolboy and ra are not in it.
