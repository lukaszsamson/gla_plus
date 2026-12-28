#!/bin/sh
# See scripts/fair_steps.exs.
cd "$(dirname "$0")/.." || exit 1
out=$(pwd -P)/_gla/fair_steps
mkdir -p "$out" || exit 1
export MIX_ENV=test
# (KEEP=1: the scenarios of the run before)
if [ "$KEEP" != 1 ]; then
  GLA_SCENARIOS="$out/scenarios" mix test --include full --seed 0 --max-cases 1 \
    --formatter ExUnit.CLIFormatter --formatter GlaPlus.FairSteps.Recorder "$@" || exit 1
fi
exec mix run --no-start scripts/fair_steps.exs "$out/scenarios" "$out/results"
