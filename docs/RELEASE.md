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
4. Run `scripts/fuzz.sh` and `scripts/fuzz.sh --race`. Reuse the printed
   seed as the final argument to investigate a failure. Compare races
   with one TLC worker so the first reported violation is repeatable.
5. Exercise the positive and negative distributed replays on a quiet machine.

   ```sh
   GLA_REPLAY_RUNS=20 mix test --include full \
     test/step130_replay_nodes_test.exs test/step131_replay_review_test.exs \
     test/step139_replay_stop_test.exs test/step141_replay_calls_test.exs \
     test/step147_replay_membership_test.exs test/step156_global_replay_test.exs \
     test/step169_replay_test.exs test/step171_global_resolver_test.exs \
     test/step174_replay_calls_test.exs
   ```

6. Run `mix hex.build`. Extract the archive's `contents.tar.gz` into an
   empty directory and use that directory as a path dependency in a
   fresh Mix project with `runtime: false`. Compile and run the packaged
   counter and accounting examples with `mix gla.check FILE --exhaustive`.
   Confirm the repaired counter and batch pass and the lost update fails
   with the expected counterexample.
7. Resolve failures and rerun affected checks before tagging and publishing.

## The tiers of the tests

| Tier | Tests | Run by |
|---|---|---|
| fast | those without a tag below | `mix test`, `scripts/check.sh` (before a push) |
| full | the fast ones and `:full` | `scripts/matrix.sh`, `mix test --include full` |
| slow | `:slow` | `scripts/slow.sh --gla` |
| upstream | `:upstream`, with their slow ones | `scripts/upstream.sh` |

A test file keeps in the fast tier at least a check that passes, a
control (a broken variant that has to be found) and, where it has one, a
comparison with real nodes or the BEAM. Tests named after a false pass
stay there too. Other tests above about five seconds are `:full`.

`:timing` marks tests that depend on real time. The scripts run them
after the others, one by one. One that belongs to the full tier has
`@tag :full` and `@tag timing: :full`.

The scripts divide the test files among VMs by the times in
`test/support/times.csv`. After larger changes, refresh them from a run of
each tier: `elixir scripts/times.exs PATH/times.csv`, with the
`times.csv` the run left in its log directory.

## Upstream checks are not a gate

`scripts/upstream.sh` and the upstream groups of `scripts/slow.sh` check
other projects' code at pinned commits: they are evidence for the guides,
not a test of GLA+, so no push or release waits for them. Run them by
choice, on one pair (`SLOW=0 scripts/upstream.sh` leaves out the ones
that take hours).
