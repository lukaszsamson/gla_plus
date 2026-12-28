#!/bin/sh
# one.sh OTP LIMIT_SECONDS NAME sync|async|all [MUTANT_EBIN]
# One scenario on the pair of OTP 27, 28 or 29, with a hard limit.
set -e
cd "$(dirname "$0")/../.." || exit 1
. campaigns/dynamic_supervisor/env.sh "$1"
limit=$2; shift 2
[ "$limit" -gt 0 ] || { echo "expected a positive time limit" >&2; exit 1; }
# TLC has a limit of its own (DS_TLC_TIMEOUT), well below the hard one: TLC
# is then ended by the check that started it, and nothing here looks for
# other processes to stop
# Leave time for startup and two TLC runs even with a short outer limit.
reserve=40
[ "$reserve" -le "$((limit / 2))" ] || reserve=$((limit / 2))
seconds=$(((limit - reserve) / 2))
[ "$seconds" -gt 0 ] || seconds=1
export DS_TLC_TIMEOUT=${DS_TLC_TIMEOUT:-$seconds}
TMPDIR=$(mktemp -d "${TMPDIR:-/tmp}/ds.XXXXXX")
export TMPDIR
trap 'rm -rf "$TMPDIR"' EXIT
if perl -e 'alarm shift; exec @ARGV or die $!' "$limit" mix run --no-compile --no-deps-check \
  campaigns/dynamic_supervisor/check.exs "$@" >"$TMPDIR/out" 2>"$TMPDIR/err" &&
  grep '^P[0-9]' "$TMPDIR/out"; then
  exit 0
fi
echo "P? $1 | $2 | NO RESULT within $limit s, or an error: $(tail -8 "$TMPDIR/err" | tr '\n' ' ' | cut -c1-600)"
exit 1
