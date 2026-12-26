#!/bin/sh
# run.sh [OTP]      (default: 28)
#
# Every scenario on one pair, one after the other, one line for each check:
#   P<number> name | mode | verdict | distinct states | seconds | ends
# The modes: async_signals false (sync) and true (async). The mutants
# of the pair in mutants.txt as well. Every check has a time limit of LIMIT seconds (default 260: 110 for
# TLC). SIGNALS and ONLY (names) narrow the run; MUTANTS=only runs the mutants
# alone, MUTANTS=no none.
set -e
cd "$(dirname "$0")/../.." || exit 1
here=campaigns/dynamic_supervisor
pair=${1:-28}; limit=${LIMIT:-260}
case ${MUTANTS:-yes} in
  yes|no|only) ;;
  *) echo "MUTANTS must be yes, no or only" >&2; exit 1 ;;
esac
set -- "$pair"
. "$here/env.sh"
out=$DS_OUT
mkdir -p "$out"
mix compile
mix run --no-compile --no-deps-check "$here/names.exs" > "$out/names"
if [ "$pair" != 27 ] && [ "${MUTANTS:-}" != no ]; then
  elixir "$here/mutants.exs" "$out/mutants" >"$out/mutants.log" 2>&1 || {
    cat "$out/mutants.log" >&2
    exit 1
  }
fi

tmp=$(mktemp -d "${TMPDIR:-/tmp}/ds.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
{
  if [ "${MUTANTS:-}" != only ]; then
    for signals in ${SIGNALS:-sync async}; do
      for name in ${ONLY:-$(cat "$out/names")}; do echo "$name $signals"; done
    done
  fi
  if [ "${MUTANTS:-}" != no ]; then
    while read -r on name signals mutant; do
      if [ "$on" = "$pair" ]; then
        printf '%s %s "%s"\n' "$name" "$signals" "$out/mutants/$mutant"
      fi
    done < $here/mutants.txt
  fi
} > "$tmp/jobs"
[ -s "$tmp/jobs" ] || { echo "no checks selected for OTP $pair" >&2; exit 1; }

# Keep the live summary without losing a worker failure to tee.
{ xargs -L 1 sh "$here/one.sh" "$pair" "$limit" < "$tmp/jobs" && touch "$tmp/finished"; } |
  tee -a "$out/summary.txt"
[ -f "$tmp/finished" ]
