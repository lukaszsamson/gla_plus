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
3. Run `JOBS=1 scripts/matrix.sh` for the six version pairs. The matrix
   excludes external library checks (`:upstream`) and slow tests.
   Run `scripts/slow.sh global` for the slow three-node OTP check.
4. Run `scripts/fuzz.sh` and `scripts/fuzz.sh --race`. Reuse the printed
   seed as the final argument to investigate a failure. Compare races
   with one TLC worker so the first reported violation is repeatable.
5. Exercise the positive and negative distributed replays on a quiet machine.

   ```sh
   GLA_REPLAY_RUNS=20 mix test \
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

## Separate upstream checks

Run external library scenarios on one selected pair. Use
`mix test $(grep -l '@moduletag :upstream' test/*_test.exs)` for the
ordinary cases. Use `scripts/slow.sh --list` to select the corresponding
slow groups. Check each group's summary for timeouts.
