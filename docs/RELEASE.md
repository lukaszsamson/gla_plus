# Release checklist

Before freezing the candidate, check the upstream Elixir and OTP release
tags and update the pins in `scripts/matrix.sh` to the latest patch of
each supported series. Install the matching asdf builds.
Use the candidate commit for every long run. CI runs a smoke suite.
The matrix checks out HEAD for each pair and shares the checkout's
`deps` directory. Run it from a clean checkout after `mix deps.get`.

1. Check the version in `mix.exs`, README and Getting started. Review
   the changelog for security changes, compatibility limits and changes
   that can turn earlier passes into counterexamples.
2. Run `mix format --check-formatted`, `MIX_ENV=test mix compile --warnings-as-errors`,
   `mix dialyzer` and `mix docs --warnings-as-errors`.
   (`DIALYZER=1 scripts/check.sh` does the first three and the fast tier.)
3. Run `scripts/matrix.sh`: the full tier of the GLA+ tests on the three
   version pairs (Elixir 1.19 on OTP 27, 1.20 on OTP 28, 1.21 on OTP 29),
   one pair after another, each in several VMs. It prints a line for
   each pair. Then run `scripts/slow.sh --gla` for the large state spaces
   of GLA+'s own tests.
4. Exercise the positive and negative distributed replays on a quiet machine.

   ```sh
   GLA_REPLAY_SOURCE=1 GLA_REPLAY_RUNS=20 mix test --include full \
     test/step130_replay_nodes_test.exs test/step131_replay_review_test.exs \
     test/step139_replay_stop_test.exs test/step141_replay_calls_test.exs \
     test/step147_replay_membership_test.exs test/step156_global_replay_test.exs \
     test/step169_replay_test.exs test/step171_global_resolver_test.exs \
     test/step174_replay_calls_test.exs test/step176_replay_timers_test.exs \
     test/step183_global_late_apply_test.exs
   ```

   Ordinary tests can reuse the compiled modules common to distributed
   scripts in one test VM. Every script still starts fresh peers and
   compiles the scenario from the working directory. `GLA_REPLAY_SOURCE=1`
   runs every standalone script directly for the release check.

   On a machine with spare cores, add `GLA_REPLAY_JOBS=4` to run up to
   four repetitions of the same script at once. The default is one.
   Each repetition still starts its own VMs and checks its own verdict.
   Leave enough CPU for the tests that use real timers.

   Run all of it on the Elixir 1.20 pair. On the other two pairs repeat
   steps 156, 171, 176 and 183 (name servers and timers): OTP 29 pauses the
   timers of a suspended process and the earlier releases do not. Give
   the run a `TMPDIR` of its own.

5. Run `mix hex.build`. Extract the archive's `contents.tar.gz` into an
   empty directory and use that directory as a path dependency in a
   fresh Mix project with `runtime: false`. Compile and run the packaged
   counter and accounting examples with `mix gla.check FILE --exhaustive`.
   Confirm the repaired counter and batch pass and the lost update fails
   with the expected counterexample.
6. Resolve failures and rerun affected checks before tagging and publishing.

## The tiers of the tests

| Tier | Tests | Run by |
|---|---|---|
| smoke | a small selection of fast tests | `TIER=smoke scripts/check.sh` (work in progress) |
| fast | those without `:full`, `:slow` or `:upstream` | `mix test`, `scripts/check.sh` (before a push) |
| full | the fast ones and `:full` | `scripts/matrix.sh`, `mix test --include full` |
| slow | `:slow` | `scripts/slow.sh --gla` |
| upstream | `:upstream`, with their slow ones | `scripts/upstream.sh` |

The development smoke tier targets 20 to 40 seconds with a warm build
and a cached TLC jar. It checks formatting and compiler warnings, then
runs a single test VM on the pinned Elixir 1.20 and OTP 28 pair. The
selection covers counterexamples, exhaustive passes and bounded runs,
translation against the BEAM, OTP state machines, CLI replay, and a
two-node model with the steps apart and together. The log is
`_gla/smoke.log`. Run `scripts/check.sh` before a push.

A test file keeps in the fast tier at least a check that passes, a
control (a broken variant that has to be found) and, where it has one, a
comparison with real nodes or the BEAM. Tests named after a false pass
stay there too. Other tests above about five seconds are `:full`.

`:timing` marks tests that depend on real time. The scripts run them
after the others, one by one. One that belongs to the full tier has
`@tag :full` and `@tag timing: :full`.

The fast and full partitions start child BEAMs with two schedulers
and busy waiting off by default. This keeps simultaneous boots of
fresh peers from competing for every core. Explicit scheduler flags
take precedence. The partition VMs themselves and the separate
`:timing` run keep their usual settings.

For short TLC checks the fast and full partitions use HotSpot's first
compiler tier to spend less time compiling the parser. Files with long
searches run separately in the same partition with normal JVM settings.
Use the TLC times from `GLA_TIMING` to update `short_checks` in
`scripts/partitions.sh`. Setting `GLA_JAVA_OPTS` (even to an empty string)
keeps one batch with your JVM settings. Timing tests run separately as
before.

To profile a partitioned run, use a fresh absolute file name per pair.
For example, on a checkout containing the profiler:

```sh
GLA_PHASES="$PWD/otp28.tsv" PAIRS=1.20.5-otp-28:28.5.0.11 scripts/matrix.sh
mix gla.profile --suite otp28.tsv
```

Each finished or timed out `TLC.run/2` appends one line. The report sums
seconds across partitions, so concurrent calls overlap in wall time.
A shared search counts as a call with no new JVM. A fallback counts one
new JVM and includes time spent trying the shared search. Calls killed
before returning and Java commands outside `TLC.run/2` are absent.

The generators of programs run in both tiers: with the size given in
each test in the full tier, and fewer programs in the fast one
(`GLA_FUZZ_*` in `scripts/partitions.sh`).

The budget is 10 minutes for the fast tier and 30 minutes for the full
one, for each pair, with eight VMs on a machine with 12 cores. A test
above about three minutes is `:slow`. None of GLA+'s own is at present,
so `scripts/slow.sh --gla` says so and runs nothing.

The scripts divide the test files among VMs by the times in
`test/support/times.csv`. After larger changes, refresh the full tier with
`elixir scripts/times.exs PATH/1.*/times.csv`, where `PATH` is the matrix
log directory. Use the three completed runs of the current matrix. The
script takes the median time per test file across runs of the same tier.
Refresh the fast tier separately with `elixir scripts/times.exs _gla/check/times.csv`
after a complete fast run.

### Splitting the matrix across hosts

On two hosts with the same commit, version pairs and tier, run
`scripts/matrix.sh --shard 1/2` on one and `scripts/matrix.sh --shard 2/2`
on the other. Each host runs its pairs in sequence. Both must pass for
the matrix to pass. The summary identifies the shard and the logs go
under `shard-1-of-2` and `shard-2-of-2` in the matrix directory.

Each file belongs to one host, including its timing tests. The split uses
the committed file weights before choosing local partitions, so `PARTS`
can differ between hosts. Use the same shard count everywhere and run
every index from 1 through that count. File and test filters cannot be
combined with `--shard`.

## Large random campaigns are not a gate

`scripts/fuzz.sh` runs the generators with several times the programs of
the full tier and a seed of the day (up to three hours), and
`scripts/fuzz.sh --race` compares `node_steps` apart and together. They
are optional evidence: run them by choice, after work on the kernel or
on what a generator covers. Give the printed seed as the last argument
to investigate a failure. Races are compared with one TLC worker, so
that the first violation reported is repeatable.

Run just the sequential and one-node differential tests with
`scripts/fuzz.sh --diff 7`. The seed fixes both the source and the list
of delays. The full tier runs seven batches and eleven races
with seed 184 by default. This covers all 49 ordered pairs of integers,
atoms, tuples, maps, empty lists, nonempty lists and binaries, plus
proper and improper list comparisons. Same-class pairs have different
operands except for the empty list, which has only one value.

With the default `GLA_FUZZ_DIFF=40`, the campaign runs 40 batches and
44 races, with 100 seeded trials per race (`GLA_FUZZ_TRIALS`). It covers
GenServer calls and casts, monitors, links, timers and tasks sharing ETS.
The full sample also exercises kill, unlink, selective receive and timer
cancellation.

Each unlink case generates two programs. One releases the child after unlinking
and waits for DOWN before looking for an EXIT. The other races unlink
against the child's exit and checks whether an EXIT already delivered
survives a selective receive. Cancelling a two-millisecond timer must
return `false` or an integer in `0..2`. After a successful cancellation
the program waits past the deadline to catch a late timeout.

The tests compare every sampled BEAM end with an exhaustive model run.
They fail on unseen model ends too, except for a correct worker result
paired with a 1 ms call timeout. For ETS the test also schedules
the actual table operations in every possible order, up to 20 per race,
even if random delays already covered all model ends. Other races retry with
wider delays. A missed end on a busy machine still needs investigation.

A missing BEAM end or an incomplete check such as a crash or deadlock
triggers reduction and writes a standalone test under `_gla/failures`.
The reducer tries simpler inputs and expression trees or shorter ETS
sequences. For a race it keeps the observed BEAM result and the delays.
For unseen model ends the test records the original program and the
sampled and unseen outcomes. Confirm that an unseen outcome is impossible
before treating it as a model defect. An unsupported program fails with
the seed and program details. The inverted guard and lost cast controls change the
generated source for the model only. They exercise the comparator and
reducer. A separate control uses `GLA_PRIV` to change the kernel's late
DOWN reason and checks that the extra model end is detected. Two other
controls disable unlink in a kernel copy and hide an ETS outcome in the
model's observation function.

## Upstream checks are not a gate

`scripts/upstream.sh` and the upstream groups of `scripts/slow.sh` check
other projects' code at pinned commits: they are evidence for the guides,
not a test of GLA+, so no push or release waits for them. Run them by
choice, on one pair (`SLOW=0 scripts/upstream.sh` leaves out the ones
that take hours).
