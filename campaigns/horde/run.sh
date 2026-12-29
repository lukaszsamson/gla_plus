#!/bin/sh
# run.sh [28|29] [NAME ...]: the scenarios (all of them, or those named) on one pair, one
# after the other; without names the mutants of mutants.txt as well. MUTANTS=only: just
# those. A scenario whose search does not finish is run again with RANDOM_RUNS=100. The
# lines go to $HORDE_OUT/summary.txt too. Limits: see one.sh.
set -e
cd "$(dirname "$0")/../.." || exit 1
here=campaigns/horde
pair=${1:-28}
[ $# -gt 0 ] && shift
sh "$here/build.sh" "$pair"
. "$here/env.sh" "$pair"
scenario() {
  line=$(sh "$here/one.sh" "$pair" "$1" || true)
  echo "$line"
  case $line in
  *"did not finish"*) RANDOM_RUNS=100 sh "$here/one.sh" "$pair" "$1" || true ;;
  esac
}

if [ $# -gt 0 ]; then
  for name in "$@"; do scenario "$name"; done | tee -a "$HORDE_OUT/summary.txt"
  exit 0
fi
elixir "$here/mutants.exs" "$HORDE_OUT/deps" "$HORDE_LIBS" "$HORDE_OUT/mutants" >"$HORDE_OUT/mutants.log" 2>&1 ||
  { tail -20 "$HORDE_OUT/mutants.log" >&2; exit 1; }
{
  if [ "${MUTANTS:-}" != only ]; then
    for name in $(sed -n 's/^  \([a-z_]*\): {[0-9]*,.*/\1/p; s/^  \([a-z_]*\):$/\1/p' "$here/scenarios.exs"); do
      scenario "$name"
    done
  fi
  grep -v '^#' "$here/mutants.txt" | while read -r name mutant; do
    sh "$here/one.sh" "$pair" "$name" "$HORDE_OUT/mutants/$mutant" </dev/null || true
  done
} | tee -a "$HORDE_OUT/summary.txt"
