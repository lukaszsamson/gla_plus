#!/bin/sh
# Compares the results of the same checks in two checkouts: for a change
# that must not change any result (the kernel's text, how TLC is run).
#
#   git worktree add --detach ../before main
#   scripts/compare_checks.sh ../before                 the list below
#   scripts/compare_checks.sh ../before test/a_test.exs these files
#   GLA_TIER=full scripts/compare_checks.sh ../before   with the full tier
#
# The tests run with their usual assertions and with a formatter that
# writes down each result (test/support/check_recorder.ex, loaded from
# this checkout). Compared: the verdict, the property, the reason, the
# counts of states, the depth, the ends, the coverage, the trace step by
# step, and which runs of TLC there were. A difference, a failed test
# run or no recorded checks gives a nonzero exit status. Records and logs
# are in _gla/compare. KEEP=1 reuses a successful run of the other tree.
cd "$(dirname "$0")/.." || exit 1
here=$(pwd -P)
other=$(cd "${1:?the other checkout}" && pwd -P) || exit 1
shift
[ $# -gt 0 ] || set -- \
  test/step1_counter_test.exs test/step3_ordering_test.exs test/step6_ets_test.exs \
  test/step9_choice_test.exs test/step15_lifecycle_test.exs test/step16_receive_test.exs \
  test/step17_statem_test.exs test/step29_clock_test.exs test/step38_supervisor_test.exs \
  test/step40_task_test.exs test/step65_laws_test.exs test/step96_three_nodes_test.exs \
  test/step99_node_restart_test.exs test/step106_random_search_test.exs \
  test/step110_node_steps_test.exs test/step114_random_speed_test.exs \
  test/step116_cover_test.exs test/step120_dead_monitor_test.exs \
  test/step124_down_on_its_way_test.exs test/step126_last_message_test.exs \
  test/step127_fewer_deliveries_test.exs test/step128_links_between_nodes_test.exs \
  test/step131_kernel_review_test.exs test/step137_linearizable_test.exs \
  test/step155_global_races_test.exs test/step167_pg_monitor_test.exs \
  test/node_steps_rows_test.exs
# (as few generated programs as the fast tier makes, the same ones each time)
export GLA_FUZZ_PROGRAMS="${GLA_FUZZ_PROGRAMS:-1}" GLA_FUZZ_STATEM="${GLA_FUZZ_STATEM:-3}" \
  GLA_FUZZ_HAND="${GLA_FUZZ_HAND:-1}" GLA_FUZZ_NODES="${GLA_FUZZ_NODES:-2}"
out=$here/_gla/compare
mkdir -p "$out" || exit 1

record() (
  tree=$1 to=$2
  shift 2
  # The formatter finishes even when a test fails. Only publish its
  # record for KEEP=1 after Mix reports success.
  rm -f "$to" || exit 1
  tmp=$(mktemp "$to.XXXXXX") || exit 1
  trap 'rm -f "$tmp"' EXIT
  cd "$tree" || exit 1
  set -- test --seed 0 --max-cases 1 --formatter ExUnit.CLIFormatter \
    --formatter GlaPlus.CheckRecorder "$@"
  # In an older checkout, load the current formatter after compilation
  # without replacing that checkout's source.
  recorder=test/support/check_recorder.ex
  if ! cmp -s "$recorder" "$here/$recorder"; then
    set -- do run --no-start -r "$here/$recorder" + "$@"
  fi
  GLA_CHECKS="$tmp" MIX_ENV=test mix "$@" >"$to.log" 2>&1
  status=$?
  tail -n 3 "$to.log"
  [ "$status" -eq 0 ] || exit "$status"
  if [ ! -s "$tmp" ]; then
    echo "No checks recorded in $tree (see $to.log)" >&2
    exit 1
  fi
  mv "$tmp" "$to"
)
if [ "$KEEP" != 1 ] || [ ! -f "$out/before" ]; then
  record "$other" "$out/before" "$@" || exit $?
fi
record "$here" "$out/after" "$@" || exit $?
MIX_ENV=test mix run --no-start -e '
  [a, b] = System.argv()
  unless GlaPlus.CheckRecorder.compare(a, b), do: System.halt(1)
' "$out/before" "$out/after"
