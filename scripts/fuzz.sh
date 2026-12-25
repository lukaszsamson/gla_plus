#!/bin/sh
# The large campaign: the generators against the BEAM with a seed of the
# day and several times the programs of the full tier. Optional, no gate
# for a push or a release (docs/RELEASE.md). A failure names its seed.
# The sizes are below; each can be set in the environment. It runs in
# several VMs (PARTS, default two for every three cores) for at most
# LIMIT seconds (default 10800); the logs are in _gla/fuzz.
#
#   scripts/fuzz.sh            seed: today's date
#   scripts/fuzz.sh 20261202   a seed
#   scripts/fuzz.sh --diff 7    expressions and racing OTP programs only
#   scripts/fuzz.sh --race 7    compare node_steps apart and together
#                               (GLA_FUZZ_RACE straight-line programs,
#                               GLA_FUZZ_GROWN programs with recursion)
cd "$(dirname "$0")/.." || exit 1
export GLA_FUZZ_FAILURES="$(pwd -P)/_gla/failures"
export GLA_FUZZ_DIFF="${GLA_FUZZ_DIFF:-40}" GLA_FUZZ_TRIALS="${GLA_FUZZ_TRIALS:-100}"
if [ "$1" = --diff ]; then
  shift
  seed=${1:-$(date +%Y%m%d)}
  echo "differential seed $seed"
  GLA_FUZZ_SEED=$seed exec mix test --include full test/differential_test.exs
fi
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
export GLA_FUZZ_SEED="$seed" GLA_FUZZ_PROGRAMS="${GLA_FUZZ_PROGRAMS:-10}" \
  GLA_FUZZ_PROTOCOLS="${GLA_FUZZ_PROTOCOLS:-40}" GLA_FUZZ_REGEX="${GLA_FUZZ_REGEX:-200000}" \
  GLA_FUZZ_NESTED="${GLA_FUZZ_NESTED:-10000000}" GLA_FUZZ_STATEM="${GLA_FUZZ_STATEM:-40}" \
  GLA_FUZZ_HAND="${GLA_FUZZ_HAND:-20}" GLA_FUZZ_NODES="${GLA_FUZZ_NODES:-40}"
cores=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)
: "${PARTS:=$((cores * 2 / 3))}"
[ "$PARTS" -ge 1 ] || PARTS=1
export MIX_ENV=test PARTS LIMIT="${LIMIT:-10800}" TIER=full
mix compile || exit 1
OUT=$(pwd -P)/_gla/fuzz exec scripts/partitions.sh \
  test/differential_test.exs test/step60_fuzz_test.exs test/step63_regex_test.exs test/step71_statem_fuzz_test.exs \
  test/step73_models2_test.exs test/step75_hand_models_fuzz_test.exs \
  test/step75_registry_fuzz_test.exs test/step75_statem_fuzz_test.exs \
  test/step88_two_node_fuzz_test.exs
