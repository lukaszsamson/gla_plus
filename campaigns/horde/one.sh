#!/bin/sh
# one.sh 28|29 NAME [MUTANT_EBIN]: one scenario. TLC_TIMEOUT (seconds, 600)
# is the limit of each of the two TLC runs, WORKERS (2) their threads.
cd "$(dirname "$0")/../.." || exit 1
. campaigns/horde/env.sh "$1"
shift
TMPDIR=$(mktemp -d "${TMPDIR:-/tmp}/horde.XXXXXX")
export TMPDIR MIX_ENV=test MIX_BUILD_PATH="$HORDE_OUT/gla_build"
export TLC_TIMEOUT=${TLC_TIMEOUT:-600}
trap 'rm -rf "$TMPDIR"' EXIT
if perl -e 'alarm shift; exec @ARGV or die $!' "$((TLC_TIMEOUT * 2 + 120))" \
  mix run --no-compile --no-deps-check campaigns/horde/check.exs "$@" \
  >"$TMPDIR/out" 2>"$TMPDIR/err" && grep '^P[0-9]' "$TMPDIR/out"; then
  exit 0
fi
echo "P? $* | NO RESULT: $(grep -v -E 'warning|│|└' "$TMPDIR/err" | grep . | tail -8 | tr '\n' ' ' | cut -c1-700)"
exit 1
