#!/bin/sh
# run.sh 27|28|29 CAMPAIGN [NAME...]
#
# The scenarios of another campaign, each with async_signals: true ("async")
# and with async_signals: :all ("all"), one check at a time. CAMPAIGN is one of
# task_stream, dynamic_supervisor, supervisor, task_supervisor, requests,
# registry, partitions; without names all of its scenarios are run. A check
# whose law of the end fails still collects the ends of all runs. A check
# whose ends are not known is run again without its laws ("ends_only").
#
# One line for each check, also in _gla/local_order/PAIR/CAMPAIGN.txt:
#   name | mode | verdict | distinct states | seconds | ends
# Reports (NAME.MODE.txt) and ends (NAME.MODE.ends) are in the directory
# _gla/local_order/PAIR/CAMPAIGN. TLC has TLC_TIMEOUT seconds (default 600)
# for one search. MODES (default "async all") narrows the run; ENDS=no leaves
# out the runs without laws, ENDS=only makes nothing else.
set -e
cd "$(dirname "$0")/../.." || exit 1
root=$PWD
here=campaigns/local_order
pair=$1; campaign=$2
[ $# -ge 2 ] || { echo "usage: run.sh 27|28|29 CAMPAIGN [NAME...]" >&2; exit 1; }
shift 2
names=$*
tlc=${TLC_TIMEOUT:-600}
limit=$((2 * tlc + 100))
base=$root/_gla/local_order/$pair
out=$base/$campaign
mkdir -p "$out" "$root/_gla/tmp"
export TMPDIR="$root/_gla/tmp"

# the toolchain and a build directory
set -- "$pair"
case $campaign in
  dynamic_supervisor|supervisor) . "campaigns/$campaign/env.sh" ;;
  *) . campaigns/task_stream/env.sh ;;
esac

under() { perl -e 'alarm shift; exec @ARGV or die $!' "$@"; }
under 600 mix compile >"$out/compile.log" 2>&1 || { cat "$out/compile.log" >&2; exit 1; }

script() {
  case $campaign in
    task_supervisor|requests) echo "campaigns/$campaign/check.exs" ;;
    registry)
      for f in model dispatch restart lock; do echo "campaigns/registry/$f.exs"; done
      echo "$here/map.exs campaigns/registry/handoff.exs" ;;
    partitions)
      echo "campaigns/partitions/unlocked.exs"
      for f in routing grow compete drain replace via; do
        echo "$here/map.exs campaigns/partitions/$f.exs"
      done ;;
    *) echo "unknown campaign: $campaign" >&2; exit 1 ;;
  esac
}

# NAME TAB script, for each scenario
list() {
  case $campaign in
    task_stream|dynamic_supervisor|supervisor)
      under 100 mix run --no-compile --no-deps-check "campaigns/$campaign/names.exs" |
        sed 's/$/	-/' ;;
    *)
      script | while read -r s; do
        # shellcheck disable=SC2086
        LIST=1 under 100 mix run --no-compile --no-deps-check $s </dev/null 2>/dev/null |
          sed -n "s|^NAME \(.*\)|\1	$s|p"
      done ;;
  esac
}

# NAME SCRIPT async|all [ends]
check() {
  ends=; [ "$4" = ends ] && ends=1
  case $campaign in
    task_stream)
      TS_ENDS=$ends TS_OUT_ROOT=$base/ts TS_TLC_TIMEOUT=$tlc \
        sh campaigns/task_stream/one.sh "$pair" "$limit" "$1" source "$3" || true ;;
    dynamic_supervisor|supervisor)
      DS_ENDS=$ends DS_OUT_ROOT=$base/ds DS_TLC_TIMEOUT=$tlc \
      SV_ENDS=$ends SV_OUT_ROOT=$base/sv SV_TLC_TIMEOUT=$tlc \
        sh "campaigns/$campaign/one.sh" "$pair" "$limit" "$1" "$3" || true ;;
    *)
      # shellcheck disable=SC2086
      ONLY=$1 SIGNALS=$3 ENDS=$ends OUT=$out TLC_TIMEOUT=$tlc \
        under "$limit" mix run --no-compile --no-deps-check $2 </dev/null >"$out/last.log" 2>&1 || true
      grep "^$1 | " "$out/last.log" || echo "$1 | $3${ends:+.ends_only} | NO RESULT: $(tail -5 "$out/last.log" | tr '\n' ' ' | cut -c1-400)" ;;
  esac
}

tab=$(printf '\t')
[ -s "$out/names" ] || list >"$out/names"
while IFS="$tab" read -r name s; do
  case " $names " in "  "|*" $name "*) ;; *) continue ;; esac
  : >"$out/pair.log"
  if [ "${ENDS:-}" != only ]; then
    for mode in ${MODES:-async all}; do check "$name" "$s" "$mode" laws; done </dev/null | tee -a "$base/$campaign.txt" "$out/pair.log"
  fi
  for mode in ${MODES:-async all}; do
    if [ "${ENDS:-}" = only ] ||
      { [ "${ENDS:-}" != no ] && grep -q "$mode | .*ends unknown$" "$out/pair.log"; }; then
      check "$name" "$s" "$mode" ends
    fi
  done </dev/null | tee -a "$base/$campaign.txt"
done <"$out/names"
