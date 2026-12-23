#!/bin/sh
# The generators against the BEAM with a seed of the day and more
# programs than the default suite runs (what CI did daily until it
# became a smoke check). A failure names its seed.
#
#   scripts/fuzz.sh            seed: today's date
#   scripts/fuzz.sh 20261202   a seed
#   scripts/fuzz.sh --race 7    compare node_steps apart and together
#                               (GLA_FUZZ_RACE straight-line programs,
#                               GLA_FUZZ_GROWN programs with recursion)
cd "$(dirname "$0")/.." || exit 1
if [ "$1" = --race ]; then
  shift
  # The comparison forces each side itself (GlaPlus.Fuzz.Race.run_both/1);
  # unset all the same, for the templates' first check of the scenario.
  unset GLA_NODE_STEPS
  seed=${1:-$(date +%Y%m%d)}
  echo "race seed $seed"
  GLA_FUZZ_SEED=$seed GLA_FUZZ_RACE=${GLA_FUZZ_RACE:-40} GLA_FUZZ_GROWN=${GLA_FUZZ_GROWN:-100} \
    exec mix test --only race test/step127_fewer_deliveries_test.exs test/step132_race_test.exs
fi

seed=${1:-$(date +%Y%m%d)}
echo "seed $seed"
GLA_FUZZ_SEED=$seed GLA_FUZZ_PROGRAMS=10 GLA_FUZZ_PROTOCOLS=40 GLA_FUZZ_REGEX=200000 GLA_FUZZ_NESTED=10000000 \
  GLA_FUZZ_STATEM=40 GLA_FUZZ_HAND=20 GLA_FUZZ_NODES=40 \
  perl -e 'alarm 10800; exec @ARGV' mix test --include full \
  test/step60_fuzz_test.exs test/step63_regex_test.exs test/step71_statem_fuzz_test.exs \
  test/step73_models2_test.exs test/step75_hand_models_fuzz_test.exs test/step88_two_node_fuzz_test.exs
