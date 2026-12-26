#!/bin/sh
# one.sh OTP LIMIT_SECONDS NAME source|model sync|async [MUTANT_EBIN]
# One scenario on the pair of OTP 27, 28 or 29, with a hard limit.
cd "$(dirname "$0")/../.." || exit 1
. campaigns/task_stream/env.sh "$1"
limit=$2; shift 2
TMPDIR=$(mktemp -d "${TMPDIR:-/tmp}/ts.XXXXXX"); export TMPDIR
line=$(perl -e 'alarm shift; exec @ARGV' "$limit" mix run --no-compile --no-deps-check \
  campaigns/task_stream/check.exs "$@" 2>"$TMPDIR/err" | grep '^P[0-9]')
if [ -n "$line" ]; then
  echo "$line"
else
  echo "P? $1 | $2-$3 | NO RESULT within $limit s, or an error: $(tail -5 "$TMPDIR/err" | tr '\n' ' ' | cut -c1-400)"
  # a TLC that outlived its mix: the one of this run of this scenario only
  for pid in $(pgrep -f "java.*$PWD/_gla/runs/ts_$1_$2_$3\."); do kill "$pid"; done
fi
rm -rf "$TMPDIR"
