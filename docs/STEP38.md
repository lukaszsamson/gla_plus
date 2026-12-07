# Step 38: review round 9; properties without TLA+; GLA+ as a dependency; the versions

Two reviews of 07d1617 and the owner's questions. What was decided is
in `docs/design/HLD_DRAFT_MERGED.txt`, section 20; this is what was found and
measured.

## Findings that held

**`Regex.compile/2` accepted what PCRE refuses.** `(?<1>a)`,
`(?<x>a)(?<x>b)` and `a{3,2}` are errors for `:re.compile/2`. The
model's check before `{:ok, pattern}` let them through, so a client
that branches on `Regex.compile/1` took the success branch in a run
marked exhaustive: a false pass. The parser of
`GlaPlus.Models.Regex` now refuses those, and with them everything
that one version of PCRE reads differently from another or that it is
not sure about: a name that begins with a digit, is used twice or is
longer than 32; a count `{n,m}` with `m < n` or above 65,535; `{,n}`
and `{ n }` (counts in PCRE2 10.43, text before); a count with nothing
to repeat; a quantifier after a quantifier or after an assertion; a
backslash at the end; `[:alpha:]` outside a class; a range that begins
with `]`. Refused means `unsupported`: the model says less than PCRE,
never more.

Compared with `:re.compile/1` on text generated from the characters of
patterns: of 1,500,000, the model accepted 799,722 and PCRE accepted
every one of them (29,273 that PCRE accepts are refused; the rest are
errors for both). 100,000 in the test, on every version of the matrix
below, which is PCRE2 on OTP 28 and 29 and PCRE on OTP 27.

**The jar.** `_gla/tools/tla2tools.jar` of the project was used when
it existed, without a look at what it was. On the development machine
it was the nightly build of TLC 1.8.0 from before the jar was pinned.
So the runs that steps 35, 36 and 37 record as "TLC 1.7.4" were made
with that build, not with 1.7.4. (Each run's `manifest.json` has
`tla2tools_pinned: false` and the digest; nobody read it.) The local
jar is used only when it is the pinned release now. Everything below
ran on 1.7.4.

**Smaller ones.** A dead process with a group leader of its own was
never cleaned up (`Unburied` did not look at `sys.ldr`). The late
`DOWN` of step 36 was an empty `timer:` line in a trace; it reads "the
DOWN message (:noproc) of a monitor of a process that was already gone
arrives". Elixir 1.19 has no `Regex.do_run/3` (`safe_run/3` goes to
the matcher too). A `%Regex{}` that is a literal (OTP 27) or an
argument of a scenario loses what PCRE compiled it to. The census
counted every regular expression as translated; it asks the matcher
now.

## A finding that did not hold: the 29%

Step 36's slow suite took 2,426 s where step 35's took 1,879 s. The
review's explanation: the late `DOWN` multiplies states wherever a
dead process is monitored, as `DBConnection.Connection.init/1` does
after its pool was killed, and those two tests are half of the suite.

Both scenarios, on the commit before step 36 and on 07d1617, one after
the other, with the pinned jar:

| | distinct states before | after | TLC before | after |
|---|---|---|---|---|
| the connection is killed | 80,106 | 80,106 | 165 s | 141 s |
| the pool dies | 42,178 | 43,378 | 102 s | 101 s |

(The first of the four runs shared the machine with another test run.)
2.8% more states in one, none in the other, no more time. The late
`DOWN` stays as it is. What the slow suite takes now is at the end of
this note.

## GLA+ as a dependency, in an umbrella

`test/step64_consumer_test.exs` builds the package as `mix hex.build`
makes it, unpacks it and uses it as an `only: [:dev, :test], runtime:
false` dependency of one application of an umbrella. The server it
checks is in a sibling application, and both have a `lib/worker.ex`.
It runs `mix gla.check` from the root and from the application, the
replay, and `mix test` in the application. What that needed:

- **Locations.** The compiler records a file relative to the directory
  of the application it compiled, so a trace said `lib/worker.ex:11`
  for a line of the other application's file. A location is now the
  path from where the check runs to the module's own source:
  `apps/provider/lib/worker.ex:11` from the root,
  `../provider/lib/worker.ex:11` from the sibling.
- **Paths in a scenario file** are looked for next to the file first.
- **`replay.exs`** failed with `undef` for any module that the
  scenario's `files:` did not compile. It adds the code paths of the
  project it was written in itself, after what `-pa` gives (so the same
  schedule can still be run on another build of a library; the first
  version put them in front and broke exactly that, which the run on
  Elixir 1.19 showed).
- **A module in a test file** exists only in memory. The check said
  that its function "is not defined", at a line of another module. It
  says what is the matter and what to do, before anything is
  translated.
- A process name that the model's TLA+ uses itself (`first`) is said to
  be that.

Not changed: runs go to `_gla/` of the directory the check is called
from, so an umbrella's root and its applications each have one.

## Properties without TLA+

Until now a property was a TLA+ module. Three ways without one
(`test/step65_laws_test.exs`, 24 tests; the guide "Scenarios and
properties" has the reference):

**An Elixir function of a view.** `invariants: [{Mod, :fun}]` holds in
every state, `finally: [{Mod, :fun}]` when a run has ended, `observe:
{Mod, :fun}` is what a finished run is reported with. The function is
compiled by the compiler that compiles the scenario's code and
evaluated by TLC on `%{state:, result:, alive:, messages:,
finished:}`. One that raises, has an effect or returns something other
than `true` or `false` stops the check as `unsupported` and says what
it did.

**Checks by name.** `checks: [:one_outcome]` needs nothing written:
for the counter of the guide it reports the two outcomes and a run
that ends with the second.

    COUNTEREXAMPLE  one_outcome: the finished runs end with 2 different observations; ...
       ...
       11 [bob    ] got reply :ok, returns :ok, EXITS with :normal
    terminal observations: %{counter: 1, alice: {:ok, :ok}, bob: {:ok, :ok}}, %{counter: 2, ...}

Also `:no_stray_messages`, `:no_leftover_processes`,
`:no_leftover_monitors`, `:no_leftover_timers`: what is left when a
run has ended. None is on by default.

**Refinement of a specification written with TLX.** TLX is a DSL that
emits TLA+ from Elixir. It has no way to name the operators of another
module, so it cannot say anything about GLA+'s state; for predicates
the Elixir functions above are the better tool. What it does well is
the other side: a small machine that says what the code is supposed to
be. `refines: [{AbstractCounter, variables: %{cnt: {Props, :count}},
constants: %{max: 2}, invariants: [:bounded]}]` asks TLX for the
module's TLA+, instantiates it with each variable given by an Elixir
function of the view, and checks that every step of the model is a
step of it. The same with the path of a `.tla` file. Increments refine
the counter that goes up by one (also the client with the lost update:
it never counts down); a client that sets the counter does not, and
the counterexample is the run. TLX is a dependency of GLA+'s tests
only.

**Laws a library ships.** A scenario and its properties are data and
Elixir functions, so a library can offer them for its users' code
without depending on GLA+. In the umbrella of the consumer test the
provider has `Provider.GlaLaws.scenarios(implementation)`; the
consumer's test calls `GlaPlus.Laws.check!/1` with it for two
implementations of the provider's behaviour. One keeps the law, the
other gets `COUNTEREXAMPLE Provider.GlaLaws.every_increment_counted/1`
with the lines of its own file.

## What the census still listed

- `gen_server:send_request/2`, `wait_response/2`,
  `receive_response/2`, `check_response/2`: the kernel already took a
  `'$gen_call'` sent by hand as a call, so these are `gen.erl`'s four
  functions written in Elixir in the prelude. Compared with the BEAM:
  the reply, two requests open at once, a server that stops in
  between, a name nobody has, `check_response/2` on messages taken by
  hand. A `receive_response/2` that times out stops the check: there
  the BEAM gives the request up and drops a late reply.
- `URI.new/1`, `new!/1`: `uri_string` from OTP's source.
- `erlang:iolist_to_iovec/1`.

Not written: md5 and the other hashes (they stay stubs), a start or a
stop with a finite timeout.

## The census

| | entry points | whole modules |
|---|---|---|
| 35 infrastructure applications, the rest of the application stubbed | 468 of 489 (95.7%) | 116 of 129 (89.9%) |
| the same, calls followed | 406 of 489 (83.0%) | 99 of 129 (76.7%) |
| all 145, stubbed | 1,000 of 1,055 (94.8%) | 311 of 345 (90.1%) |
| all 145, calls followed | 905 of 1,055 (85.8%), was 903 | 271 of 345 (78.6%), was 268 |

Only the last line moved (`send_request`). What blocks the most
modules there: floats 26, md5 and other BIFs 23, more than one node 14,
functions of `String` and `:binary` 13, no Core Erlang 10.

The census now asks the matcher about every regular expression written
in the code. That changed no line of the table: in all compiled
modules of the corpus (the same module in several builds counted each
time) 8,160 expressions are ones the matcher takes and 503 are not,
and the 503 are in 16 modules (Earmark's parser, Credo's checks,
Dialyxir), none of which is on a path from a process's entry point.

## The versions

The owner's range: Elixir 1.19 to 1.21 on OTP 27 to 29. Elixir 1.19
does not run on OTP 29, so there are five pairs of released versions,
and the development branch. The default suite on each, in a worktree of
its own with its own build and its own checkouts of the upstream
projects, TLC 1.7.4.

The first round (commit 1a559d1) found, besides two tests that this
step's own change to the replay had broken on every version:

- Elixir 1.19 and 1.20.4: `URI.encode/2` is a comprehension into a
  binary there, which is the primop `bs_init_writable`; it was not
  translated. It is now (an empty binary; the size is a hint).
- `URI.parse/1` gives a port above 65,535 as the number up to Elixir
  1.20.4 and as `nil` from 1.20.5 on. The prelude's `uri_parse/1`,
  written against 1.21, follows the version it is compiled with.
- OTP 27: `supervisor` computes `Now - Period` when a child is
  restarted. Five tests gave their scenario `min_int: 0` and were
  `inconclusive` there, which is the right answer to that bound.
- Run with `MIX_BUILD_ROOT` set, the tests built the upstream projects
  into that directory and did not find them.

The second round, commit 8966112, every test of the default suite:

| Elixir | OTP | result | time |
|---|---|---|---|
| 1.19.4 | 27.3.4.6 | 811 passed, 15 excluded | 2,556 s |
| 1.19.4 | 28.5.0.8 | 811 passed, 15 excluded | 2,224 s |
| 1.20.4 | 27.3.4.6 | 811 passed, 15 excluded | 2,695 s |
| 1.20.4 | 29.1.1 | 811 passed, 15 excluded | 2,588 s |
| 1.21-dev (25b22f7) | 28.5.0.1 | 811 passed, 15 excluded | 2,231 s |

(Two or three of them ran at the same time on twelve cores; the times
say nothing about a suite alone.) Not run: 1.20 on OTP 28 as a pair of
its own (1.20.5 on OTP 28 ran the suite of step 35; 1.19 and 1.21 ran
this one on OTP 28), 1.21-dev on OTP 29, the slow suite on anything
but 1.21-dev.

`mix.exs` asks for `~> 1.19`. The pairs are run on a developer's
machine with `scripts/matrix.sh` (versions from asdf, a worktree of
HEAD and a build for each pair); `.github/workflows/ci.yml` is a quick
check only: formatting, warnings, dialyzer and six small suites on one
pair.

## Verification

- Default suite: the table above (811 tests on each of five pairs).
- Slow suite, Elixir 1.21-dev, OTP 28, TLC 1.7.4, nothing else
  running, commit 668f593: 15 passed, 1,967 s. Step 35 had
  1,879 s and step 36 2,426 s (both with the 1.8.0 nightly jar). The
  29% of step 36 are not there; what they were in that one run is not
  known.
- `mix dialyzer` passes (33 reports ignored, each with its reason);
  `mix compile --force`, `mix docs` and `mix format --check-formatted`
  are clean.
- `mix hex.build` is part of the suite now (the consumer test unpacks
  what it builds).

Known and not fixed: the order in which a map with atom keys is
enumerated; `String.to_existing_atom/1` for an atom the scenario's
code does not contain; hashes (md5, phash2); the view of a property
function has no ETS tables, names or monitors yet.
