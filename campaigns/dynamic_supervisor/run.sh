#!/bin/sh
# run.sh [OTP]      (default: 28)
#
# Every scenario on one pair, one after the other, one line for each check:
#   P<number> name | mode | verdict | distinct states | seconds | ends
# The modes: async_signals false (sync) and true (async). The mutants
# of the pair in mutants.txt as well. Every check has a time limit of LIMIT seconds (default 260: 110 for
# TLC). SIGNALS and ONLY (names) narrow the run; MUTANTS=only runs the mutants
# alone, MUTANTS=no none.
cd "$(dirname "$0")/../.." || exit 1
here=campaigns/dynamic_supervisor
pair=${1:-28}; limit=${LIMIT:-260}
( . $here/env.sh "$pair"; mix compile 2>&1 | tail -1
  mkdir -p "$DS_OUT"
  elixir $here/names.exs > "$DS_OUT/names"
  [ "$pair" != 27 ] && elixir $here/mutants.exs "$DS_OUT/mutants" 2>&1 | grep -v warning >"$DS_OUT/mutants.log"
  true ) || exit 1
out=${DS_OUT_ROOT:-$PWD/_gla/dynamic_supervisor}/$pair
{
  if [ "${MUTANTS:-}" != only ]; then
    for signals in ${SIGNALS:-sync async}; do
      for name in ${ONLY:-$(cat "$out/names")}; do echo "$name $signals"; done
    done
  fi
  if [ "${MUTANTS:-}" != no ]; then
    while read -r on name signals mutant; do
      [ "$on" = "$pair" ] && echo "$name $signals $out/mutants/$mutant"
    done < $here/mutants.txt
  fi
} | xargs -L 1 sh $here/one.sh "$pair" "$limit" | tee -a "$out/summary.txt"
