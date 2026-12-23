#!/bin/sh
# The large explorations (the tests tagged :slow), which no other run
# includes, in named groups that run one after the other. Each group has
# a time limit of its own and a log of its own (_gla/slow/GROUP.log),
# and ends with one line in the summary (_gla/slow/summary.log, and on
# the terminal). A single slow test can take well over an hour, so a
# limit for the whole run would cut the last groups short; a group that
# is stopped by its limit says TIMEOUT and the next one starts.
#
#   scripts/slow.sh                 every group, in the order below
#   scripts/slow.sh group97 group94 these groups only (to run one again)
#   scripts/slow.sh --from group98  the groups from this one on (to resume)
#   scripts/slow.sh --gla           the groups that test GLA+ itself: what a
#                                   release runs (none at present: they fit
#                                   in the full tier). The others (upstream)
#                                   check other projects' code and are no gate
#   scripts/slow.sh --list          the groups, their limits, kinds and files
#
# SLOW_LIMIT=SECONDS gives every group that limit instead of its own.
# Extra arguments for mix test go after --: scripts/slow.sh group97 -- --seed 0
# Exit status: 0 when every group that ran passed, 1 otherwise.
cd "$(dirname "$0")/.." || exit 1

# name, limit in seconds, kind (gla or upstream), files (a test file can be
# in one group only)
groups() {
  cat <<'EOF'
tracker  3600  upstream test/step10_tracker_lossy_test.exs test/step14_shard_model_test.exs
db       3600  upstream test/step23_db_connection_test.exs test/step43_db_tree_test.exs
oban     3600  upstream test/step87_oban_peer_test.exs test/step92_highlander_test.exs
group94  10800 upstream test/step94_group_two_shards_test.exs
group97  10800 upstream test/step97_group_restart_test.exs
group98  7200  upstream test/step98_group_three_nodes_test.exs
group101 7200  upstream test/step101_group_node_restart_test.exs test/step102_group_shard_node_restart_test.exs
group104 10800 upstream test/step104_group_published_issues_test.exs
group109 10800 upstream test/step109_group_data_process_test.exs
group111 14400 upstream test/step111_group_laws_test.exs
group125 5400  upstream test/step125_group_repair_paths_test.exs
EOF
}

all=$(groups | awk '{print $1}')

# (a file with slow tests that no group has would never run)
grep -l -E '@(module|describe)?tag[ (]:slow' test/*.exs | while read -r f; do
  groups | grep -qE " $f( |\$)" || echo "slow.sh: $f has slow tests and is in no group" >&2
done
chosen=""
from=""
mode=""

while [ $# -gt 0 ]; do
  case "$1" in
    --list) mode=list ;;
    --gla)
      gla=$(groups | awk '$3 == "gla" {print $1}')
      [ -n "$gla" ] || { echo "slow.sh: no group tests GLA+ itself now"; exit 0; }
      chosen="$chosen $gla" ;;
    --from) shift; from="$1" ;;
    --) shift; break ;;
    -*) echo "slow.sh: unknown option $1" >&2; exit 2 ;;
    *) chosen="$chosen $1" ;;
  esac
  shift
done

if [ "$mode" = list ]; then
  groups | awk '{printf "%-9s %6d s  %-8s  ", $1, $2, $3; for (i = 4; i <= NF; i++) printf "%s ", $i; print ""}'
  exit 0
fi

for g in $chosen $from; do
  echo "$all" | grep -qx "$g" || { echo "slow.sh: no group $g; see --list" >&2; exit 2; }
done

if [ -z "$chosen" ]; then
  if [ -n "$from" ]; then
    chosen=$(echo "$all" | awk -v f="$from" '$0 == f {on = 1} on')
  else
    chosen=$all
  fi
fi

mkdir -p _gla/slow
summary=_gla/slow/summary.log
# shellcheck disable=SC2086
echo "== $(date '+%Y-%m-%d %H:%M:%S') slow.sh$(printf ' %s' $chosen)" >> "$summary"
failed=0

for g in $chosen; do
  line=$(groups | awk -v g="$g" '$1 == g')
  limit=${SLOW_LIMIT:-$(echo "$line" | awk '{print $2}')}
  files=$(echo "$line" | awk '{for (i = 4; i <= NF; i++) printf "%s ", $i}')
  log=_gla/slow/$g.log
  started=$(date +%s)

  # shellcheck disable=SC2086
  perl -e "alarm $limit; exec @ARGV" mix test --only slow $files "$@" > "$log" 2>&1
  status=$?
  took=$(( $(date +%s) - started ))

  # (ExUnit's last count: "N tests, M failures", or "Result: N passed, ..."
  # and "Result: X/N passed" of Elixir 1.20 and later)
  counts=$(grep -E '[0-9]+ tests?, [0-9]+ failures?|Result: [0-9]+(/[0-9]+)? passed' "$log" | tail -1)

  case $status in
    0) verdict=ok ;;
    142) verdict="TIMEOUT after ${limit} s"; failed=1 ;;
    *) verdict="FAILED (exit $status)"; failed=1 ;;
  esac

  out="$g: $verdict in ${took} s; ${counts:-no count}; log $log"
  echo "$out"
  echo "$out" >> "$summary"
done

exit $failed
