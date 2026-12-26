#!/bin/sh
# one.sh OTP LIMIT_SECONDS NAME sync|async [MUTANT_EBIN]
# One scenario on the pair of OTP 27, 28 or 29, with a hard limit.
cd "$(dirname "$0")/../.." || exit 1
. campaigns/dynamic_supervisor/env.sh "$1"
limit=$2; shift 2
# TLC has a limit of its own (DS_TLC_TIMEOUT), well below the hard one: TLC
# is then ended by the check that started it, and nothing here looks for
# other processes to stop
export DS_TLC_TIMEOUT=${DS_TLC_TIMEOUT:-$(((limit - 40) / 2))}
TMPDIR=$(mktemp -d "${TMPDIR:-/tmp}/ds.XXXXXX"); export TMPDIR
line=$(perl -e 'alarm shift; exec @ARGV' "$limit" mix run --no-compile --no-deps-check \
  campaigns/dynamic_supervisor/check.exs "$@" 2>"$TMPDIR/err" | grep '^P[0-9]')
echo "${line:-P? $1 | $2 | NO RESULT within $limit s, or an error: $(tail -8 "$TMPDIR/err" | tr '\n' ' ' | cut -c1-600)}"
rm -rf "$TMPDIR"
