#!/bin/sh
# run.sh [OTP] [JOBS]      (default: 28, 6 at a time)
#
# Every scenario on one pair, one line for each check:
#   P<property> name | mode | verdict | distinct states | seconds | ends
# The modes: source (the installed Elixir's stream code) and model (the
# written lib/gla_plus/models/task_stream.ex), each with async_signals false
# (sync) and true (async). On 28 the mutants as well. Every check has a time
# limit of LIMIT seconds (default 960). STREAMS, SIGNALS and ONLY (names)
# narrow the run; MUTANTS=only runs the mutants alone, MUTANTS=no none.
# TS_ENDS=1 drops the laws and collects the ends of all runs (for
# compare.exs, where a crash stops the laws' run); TS_RANDOM=N makes N random
# runs instead of the exhaustive search.
cd "$(dirname "$0")/../.." || exit 1
here=campaigns/task_stream
pair=${1:-28}; jobs=${2:-6}; limit=${LIMIT:-960}
( . $here/env.sh "$pair"; mix compile 2>&1 | tail -1
  mkdir -p "$TS_OUT"
  elixir $here/names.exs > "$TS_OUT/names"
  [ "$pair" = 28 ] && elixir $here/mutants.exs "$TS_OUT/mutants" >/dev/null 2>&1
  true ) || exit 1
out=${TS_OUT_ROOT:-$PWD/_gla/task_stream}/$pair
export TS_TLC_TIMEOUT=${TS_TLC_TIMEOUT:-$(((limit - 60) / 2))}
{
  if [ "${MUTANTS:-}" != only ]; then
    for signals in ${SIGNALS:-sync async}; do
      for stream in ${STREAMS:-source model}; do
        for name in ${ONLY:-$(cat "$out/names")}; do echo "$name $stream $signals"; done
      done
    done
  fi
  if [ "$pair" = 28 ] && [ "${MUTANTS:-}" != no ]; then
    while read -r name mutant; do
      case $name in ''|'#'*) ;; *) echo "$name source sync $out/mutants/$mutant" ;; esac
    done < $here/mutants.txt
  fi
} | xargs -P "$jobs" -L 1 sh $here/one.sh "$pair" "$limit" |
  tee "$out/summary${TS_ENDS:+.ends}${TS_RANDOM:+.random}.txt"
