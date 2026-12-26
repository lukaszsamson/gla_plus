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
set -e
cd "$(dirname "$0")/../.." || exit 1
here=campaigns/task_stream
pair=${1:-28}; jobs=${2:-6}; limit=${LIMIT:-960}
case ${MUTANTS:-yes} in
  yes|no|only) ;;
  *) echo "MUTANTS must be yes, no or only" >&2; exit 1 ;;
esac
set -- "$pair"
. "$here/env.sh"
out=$TS_OUT
mkdir -p "$out"
mix compile
mix run --no-compile --no-deps-check "$here/names.exs" > "$out/names"
if [ "$pair" = 28 ] && [ "${MUTANTS:-}" != no ]; then
  elixir "$here/mutants.exs" "$out/mutants" >"$out/mutants.log" 2>&1 || {
    cat "$out/mutants.log" >&2
    exit 1
  }
fi

tmp=$(mktemp -d "${TMPDIR:-/tmp}/ts.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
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
      case $name in ''|'#'*) continue ;; esac
      printf '%s source sync "%s"\n' "$name" "$out/mutants/$mutant"
    done < $here/mutants.txt
  fi
} > "$tmp/jobs"
[ -s "$tmp/jobs" ] || { echo "no checks selected for OTP $pair" >&2; exit 1; }

# Keep the live summary without losing a worker failure to tee.
{ xargs -P "$jobs" -L 1 sh "$here/one.sh" "$pair" "$limit" < "$tmp/jobs" && touch "$tmp/finished"; } |
  tee "$out/summary${TS_ENDS:+.ends}${TS_RANDOM:+.random}.txt"
[ -f "$tmp/finished" ]
