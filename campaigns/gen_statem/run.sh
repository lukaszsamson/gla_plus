#!/bin/sh
# run.sh [OTP]      (default: 28)
#
# Every scenario on one pair, one after the other, one line for each check
# (see check.exs). SIGNALS ("sync async"; default sync: false for
# async_signals), ONLY (names of scenarios) and MODULES (H S HE SE HN) narrow
# or widen the run. On 28 the mutants of mutants.txt as well: MUTANTS=only
# runs them alone, MUTANTS=no none. All checks run in one VM: TLC has 100 s
# for each, and the whole run LIMIT seconds (default 7200). The run fails if a
# check gave no line or a mutant survived.
set -e
cd "$(dirname "$0")/../.." || exit 1
here=campaigns/gen_statem
pair=${1:-28}; limit=${LIMIT:-7200}
case ${MUTANTS:-yes} in
  yes|no|only) ;;
  *) echo "MUTANTS must be yes, no or only" >&2; exit 1 ;;
esac
set -- "$pair"
. "$here/env.sh"
out=$GS_OUT
mkdir -p "$out"
mix compile
mix run --no-compile --no-deps-check "$here/names.exs" > "$out/names"
if [ "$pair" = 28 ] && [ "${MUTANTS:-}" != no ]; then
  elixir "$here/mutants.exs" priv "$out/mutants"
fi

tmp=$(mktemp -d "${TMPDIR:-/tmp}/gs.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
{
  if [ "${MUTANTS:-}" != only ]; then
    for signals in ${SIGNALS:-sync}; do
      while read -r name module _; do
        case " ${ONLY:-$name} " in *" $name "*) ;; *) continue ;; esac
        case " ${MODULES:-$module} " in *" $module "*) ;; *) continue ;; esac
        echo "$name $module $signals"
      done < "$out/names"
    done
  fi
  if [ "$pair" = 28 ] && [ "${MUTANTS:-}" != no ]; then
    while read -r name module mutant; do
      case $name in '#'*) continue ;; esac
      printf '%s %s sync %s\n' "$name" "$module" "$out/mutants/$mutant"
    done < $here/mutants.txt
  fi
} > "$tmp/jobs"
[ -s "$tmp/jobs" ] || { echo "no checks selected for OTP $pair" >&2; exit 1; }

export GS_TLC_TIMEOUT=${GS_TLC_TIMEOUT:-100}
TMPDIR=$tmp perl -e 'alarm shift; exec @ARGV or die $!' "$limit" \
  mix run --no-compile --no-deps-check "$here/check.exs" "$tmp/jobs" 2> "$out/errors.txt" |
  tee "$tmp/lines"
grep '^P[0-9]' "$tmp/lines" >> "$out/summary.txt"
asked=$(wc -l < "$tmp/jobs"); got=$(grep -c '^P[0-9]' "$tmp/lines")
if [ "$asked" -ne "$got" ]; then
  echo "$got lines for $asked checks: see $out/errors.txt" >&2
  exit 1
fi
if grep -q 'SURVIVED' "$tmp/lines"; then exit 1; fi
