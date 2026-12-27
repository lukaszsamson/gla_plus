#!/bin/sh
# one.sh OTP LIMIT_SECONDS NAME MODULE sync|async [MUTANT_DIR]
# One scenario on the pair of OTP 27, 28 or 29, with a hard limit.
set -e
cd "$(dirname "$0")/../.." || exit 1
. campaigns/gen_statem/env.sh "$1"
limit=$2; shift 2
[ "$limit" -gt 0 ] || { echo "expected a positive time limit" >&2; exit 1; }
# TLC has a limit of its own, well below the hard one, so that the check that
# started it also ends it
reserve=60
[ "$reserve" -le "$((limit / 2))" ] || reserve=$((limit / 2))
export GS_TLC_TIMEOUT=${GS_TLC_TIMEOUT:-$(((limit - reserve) / 2 + 1))}
TMPDIR=$(mktemp -d "${TMPDIR:-/tmp}/gs.XXXXXX")
export TMPDIR
trap 'rm -rf "$TMPDIR"' EXIT
if perl -e 'alarm shift; exec @ARGV or die $!' "$limit" mix run --no-compile --no-deps-check \
  campaigns/gen_statem/check.exs "$@" >"$TMPDIR/out" 2>"$TMPDIR/err" &&
  grep '^P[0-9]' "$TMPDIR/out"; then
  exit 0
fi
echo "P? $1 $2 | $3 | NO RESULT within $limit s, or an error: $(tail -8 "$TMPDIR/err" | tr '\n' ' ' | cut -c1-600)"
exit 1
