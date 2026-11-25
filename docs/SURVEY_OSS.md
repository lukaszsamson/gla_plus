# Census of process code in open-source projects: what 80% needs

Run on 2026-11-25 over every compiled application found in three local
directories of checkouts and their dependencies, plus Elixir's own `elixir`
and `logger`: **144 applications, 4,176 modules** (test support excluded).

    mix gla.census name=path/to/ebin ...        # GlaPlus.Census
    GLA_CENSUS_ONLY=app1,app2  GLA_CENSUS_DEPTH=deep  GLA_CENSUS_DETAIL=8

## What was counted

An **entry point** is a behaviour callback that runs in a process holding
state, or a function with a bare `receive`. 1,187 were found (a module
with two kinds appears in two rows):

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
| gen_statem | 5 | 11 | |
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

| | All 144 applications | Infrastructure only |
|---|---|---|
| Entry points (without supervisors) | 1,144 | 578 |
| Translate as they are | 245 (21%) | 157 (27%) |
| With the environment stubbed | 502 (44%) | 245 (42%) |
| The same, following calls through the whole application | 407 (36%) | 207 (36%) |

"Infrastructure" is the 35 applications where a concurrency error costs
data or availability: db_connection, postgrex, myxql, tds, exqlite, ecto,
ecto_sql, phoenix, phoenix_pubsub, phoenix_live_view, finch, mint,
nimble_pool, oban, bandit, thousand_island, cowboy, ranch, plug, hackney,
req, telemetry, dns_cluster, elli, mochiweb, absinthe, Elixir's `elixir`
and `logger`, and their small companions. The rest is applications
(livebook, kino, nx) and tooling (credo, ex_doc, dialyxir, benchee).

## What reaches 80%, infrastructure first

The smallest set of features found that brings the infrastructure entry
points to 80% is 17 of the 33 that block anything. In the order in which
each adds most:

| Cumulative | Feature | Blocks | Most frequent exact sites |
|---|---|---|---|
| 46% | effects in a recursive function | 102 (18%) | 78 receive loops, 40 other loops |
| 49% | binary construction, interpolation, `inspect` | 138 (24%) | `<<>>` (118), `to_string/1` (88), `inspect/1` (79) |
| 51% | `try` / `rescue` / `catch` / `after` | 107 (19%) | `try` (104), re-raise (67) |
| 53% | `raise` that ends the process | 62 (11%) | `RuntimeError` (40), `:erlang.error/3` (28) |
| 55% | binary BIFs | 72 (12%) | `iolist_to_binary/1` (38), `byte_size/1` (35), `binary_to_atom/1` (19) |
| 58% | more pure `:erlang` BIFs | 77 (13%) | `setelement/3` (55), `rem/2` (7), `is_record/3` (5) |
| 61% | dynamic calls | 54 (9%) | `apply/3` (37), `function_exported?/3` (21) |
| 64% | more of `Enum` / `:lists` | 69 (12%) | `map_reduce/3`, `chunk_every/2`, `max/1`, `drop/2`, `find/3` |
| 66% | `:queue`, `:dict` | 28 (5%) | `:queue.in/2`, `out/1`, `new/0` |
| 68% | binary pattern matching | 57 (10%) | |
| 70% | `String`, `:binary` functions | 38 (7%) | `replace/3`, `split/2`, `:binary.copy/1` |
| 72% | process information and housekeeping | 33 (6%) | `Process.info/2` (14), `garbage_collect` (10), `group_leader/0` |
| 73% | process dictionary | 34 (6%) | `:erlang.put/2`, `Process.get/2` |
| 75% | effects in a closure outside a loop call | 44 (8%) | a send, call or runtime operation (35), a receive (13) |
| 78% | `:proc_lib`, `:sys` | 20 (3%) | `:sys.handle_system_msg/6` (11), `:proc_lib.hibernate/3` (9) |
| 80% | `Integer.parse/1`, `struct!/2` | 13 (2%) | |
| 81% | more ETS operations | 19 (3%) | `lookup_element/3` (7), `match/2`, `match_delete/2` |

With that set, 90 of the 154 infrastructure modules have every entry point
covered. By kind: GenServer 207 of 265, bare receive 90 of 126,
DBConnection 73 of 77, handlers 59 of 63, gen_statem 9 of 9.

Over all 144 applications the picture is the same with a different order:
15 features reach 80%, led by binary construction (25% of entry points,
mostly LiveView code), binary matching, effects in recursive functions,
and `Enum`. Following calls through the whole application, 23 to 24
features are needed, because every entry point then reaches more code;
this is the pessimistic bound, since a run only fails on what it reaches.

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

## Order of work, weighted by what correctness depends on

1. **Effects in recursive functions and in closures.** The largest single
   gain for infrastructure, and the only way to model a process written as
   a receive loop: ranch and cowboy connections, hackney streams,
   `Task.Supervised`, `GenEvent`, `DBConnection.Holder` checkouts,
   `NimblePool`. Loops that reply to queued callers one by one are the same
   limit.
2. **`try` / `catch` / `after`, and `raise`.** Error handling is where
   pools and connections go wrong: `DBConnection.Connection` (7 sites),
   `NimblePool` (19), `Bandit.HTTP2.Handler` (15), `Oban.Peers.Database`
   (8), `Phoenix.LiveView.Channel` (12). Needs the error result to carry
   the heap. `raise` alone is cheap: it is an exit with a reason.
3. **The rest of the GenServer protocol in the kernel:** `terminate/2`
   (with `trap_exit` and the parent's exit), `handle_continue/2`, timeout
   and hibernate return forms, `GenServer.call` timeouts caught by the
   caller.
4. **Strings as opaque values.** Most binary construction is a log or
   error message; treating the result as an opaque value removes the
   largest count for little work. Binary BIFs and binary pattern matching
   are protocol parsing (`Postgrex.Protocol`, HTTP/2 frames): better
   replaced by stubs than modelled.
5. **Pure library code:** `setelement/3` (Erlang records in ranch, cowboy,
   hackney: 55 entry points), `:queue` and `:dict` (the waiting lists of
   `DBConnection.Ownership.Proxy`, `Postgrex.TypeServer`, `NimblePool`,
   `hackney_pool`), the listed `Enum` functions.
6. **Dynamic calls and the process dictionary:** `apply/3`,
   `function_exported?/3`; `put`/`get`; `Process.info`, `hibernate` and
   `garbage_collect` as operations without effect on the model.
7. **Processes started during a run and supervision:** `spawn`, `Task`,
   `DynamicSupervisor.start_child`, restart strategies.
8. **Shared state:** reads of another process's ETS table, the remaining
   ETS operations, `persistent_term`, Registry and pg, `node()`.

Steps 1 to 6 are the 80% set. Steps 3, 7 and 8 are what decides whether
the properties worth checking (no lost checkout, no orphaned connection,
restart leaves the registry consistent) can be stated at all.

## Limits of this census

- Static and all-or-nothing per entry point: one unsupported site anywhere
  marks it, reachable in a scenario or not.
- "With the environment stubbed" assumes a stub for logging, telemetry,
  time, sockets and files, for calls into other libraries, and for calls
  into other modules of the same application (44% of infrastructure entry
  points have one). In a scenario those modules are either included, which
  moves the count towards the whole-application figures, or stubbed by
  hand.
- It starts from callbacks and receive functions. Client API functions
  that run in the caller are not walked.
- It says nothing about state-space size.
- The set is what was checked out locally. gen_stage, broadway, horde,
  cachex, redix, libcluster, poolboy and ra are not in it; an attempt to
  fetch them was not permitted in this session.
- A call through a module held in a variable is counted as supported, as
  the compiler resolves it among the scenario's modules.
