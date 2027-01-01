#!/bin/sh
# Runs one tier of the tests in several VMs at the same time, in a
# checkout that is compiled already. scripts/matrix.sh, scripts/check.sh
# and scripts/upstream.sh use it; it is not meant to be run by hand.
#
#   TIER   fast, full, or upstream (upstream-default: without :slow)
#   PARTS  partitions
#   LIMIT  seconds for the whole run
#   OUT    a directory for the logs and the partitions' files (absolute)
#
# Arguments: test files (none: all that have tests of the tier) and
# options for `mix test`.
#
# Each partition is a copy of the sources with a `_gla` and a TMPDIR of
# its own, because tests write files with fixed names there, and names
# made with System.unique_integer/1 are unique in one VM only. Each copy
# gets its own build too. The fast and full tiers use the very same
# sources as the build made just before this script. Keep the beam files
# even though their debug info names the original checkout. Fixtures are
# still compiled in the partition. test/support/times.csv says how long
# each file takes; the files are divided by that. Tests tagged :timing
# (real time decides what they see) run after the partitions, one by one.
#
# OUT/N.log, OUT/timing.log and OUT/times.csv (for scripts/times.exs) stay.
# The last line printed is the summary. Exit status 1 if anything failed.
# (read to its end before it starts: it can be edited during a long run)
{
: "${TIER:=fast}"
: "${PARTS:=8}"
: "${LIMIT:=3600}"
: "${OUT:?a directory for the logs}"
start=$(date +%s)
export GLA_TIER="$TIER"
# (GLA_SHARE_TLC=1 lets the second search of a model use the JVM of the
# first. It is not set here: the tiers run TLC the way a check does without
# it. test/tlc_follow_up_test.exs compares the two.)
unset MIX_BUILD_ROOT MIX_BUILD_PATH
[ -d "_build/${MIX_ENV:=test}" ] || { echo "partitions.sh: compile first" >&2; exit 1; }
export MIX_ENV

# The generators make fewer programs in the fast tier. In the full one
# each test has its own size (a default in the test); scripts/fuzz.sh is
# the large campaign (optional, docs/RELEASE.md).
if [ "$TIER" = fast ]; then
  export GLA_FUZZ_PROGRAMS="${GLA_FUZZ_PROGRAMS:-1}" GLA_FUZZ_STATEM="${GLA_FUZZ_STATEM:-3}" \
    GLA_FUZZ_HAND="${GLA_FUZZ_HAND:-1}" GLA_FUZZ_NODES="${GLA_FUZZ_NODES:-2}"
fi

shard=""
if [ "$1" = --shard ]; then
  [ "$#" -eq 2 ] && [ -n "$2" ] || { echo "use --shard INDEX/COUNT alone" >&2; exit 1; }
  shard=$2
  shift 2
fi
files=""
for arg; do
  shift
  case "$arg" in
    test/*.exs|test/*.exs:*) files="$files $arg" ;;
    *) set -- "$@" "$arg" ;;
  esac
done

all=$(find test -name '*_test.exs' -not -path 'test/fixtures/*' | sort)
# shellcheck disable=SC2086
upstream=$(grep -lE '@(module|describe)?tag :upstream' $all)
whole_suite=no
if [ -z "$files" ]; then
  whole_suite=yes
  case "$TIER" in
    upstream*) files=$upstream ;;
    *)
      # (a file all of whose tests are upstream's has nothing to run)
      # shellcheck disable=SC2086
      whole=$(grep -lE '@moduletag :upstream' $all)
      for f in $all; do
        echo "$whole" | grep -qx "$f" || files="$files $f"
      done
      ;;
  esac
fi

for f in $files; do
  [ -f "${f%%:*}" ] || { echo "partitions.sh: no file ${f%%:*}" >&2; exit 1; }
done

rm -rf "$OUT"
mkdir -p "$OUT" || exit 1
export GLA_TIMES="$OUT/times.csv"
: >"$GLA_TIMES"

# The longest file first, each to the partition with the least to do. A
# file without a recorded time counts as 20 s.
# shellcheck disable=SC2086
printf '%s\n' $files | awk -F, -v tier="${TIER%%-*}" '
  FILENAME != "-" { if ($1 == tier) ms[$2] = $3; next }
  { f = $1; sub(/:.*/, "", f); print (f in ms ? ms[f] : 20000), $1 }
' test/support/times.csv - | LC_ALL=C sort -k1,1rn -k2 |
  awk -v parts="$PARTS" -v out="$OUT" -v shard="$shard" -f scripts/assign.awk || exit 1

# Only this host should run the timing tests of its assigned files.
if [ -n "$shard" ]; then files=$(cat "$OUT"/*.files) || exit 1; fi

# (a clone where the disk can)
clone() { cp -cR "$1" "$2" 2>/dev/null || { rm -rf "$2"; cp -R "$1" "$2"; }; }

# A copy of the sources (uncommitted changes and new files too), without
# .claude: agent worktrees there are whole checkouts with their builds.
copy() {
  mkdir -p "$1/tmp" "$1/src/_gla" || return 1
  git ls-files -co --exclude-standard -- . ':!.claude' | while IFS= read -r f; do
    [ -e "$f" ] && printf '%s\n' "$f"
  done | tar -cf - -T - | tar -xf - -C "$1/src" || return 1
  ln -sfn "$(cd deps && pwd -P)" "$1/src/deps"
  mkdir "$1/src/_build" && clone "_build/$MIX_ENV" "$1/src/_build/$MIX_ENV" || return 1
  # (the checkouts of other projects)
  case "$TIER" in
    upstream*) [ ! -d _gla/upstream ] || clone _gla/upstream "$1/src/_gla/upstream" ;;
  esac
}

# Train HotSpot once on the small term fixture. Only the JVM classes
# are shared. Each TLC invocation still parses and checks its own model.
# The archive belongs to this run (same java and jar); unsupported JVMs
# keep the usual flags. GLA_JAVA_OPTS is split on whitespace.
archive=""
if [ "$TIER" = full ] && [ "$whole_suite" = yes ] &&
   [ -z "${GLA_JAVA_OPTS+x}${GLA_CHECKS+x}${GLA_FAST_FP+x}" ]; then
  case "$#:$1:$OUT" in
    *[[:space:]]*) ;;
    0::*|2:--seed:*)
      if mix run --no-compile --no-deps-check --no-start scripts/tlc_archive.exs >"$OUT/archive.log" 2>&1 &&
         [ -s "$OUT/tlc.jsa" ]; then
        archive=" -Xshare:auto -XX:SharedArchiveFile=$OUT/tlc.jsa"
      fi ;;
  esac
fi

# HotSpot's first compiler tier gets through parsing and semantic analysis
# sooner. Keep the optimizing compiler for files with long searches (from
# GLA_TIMING), for timing tests and for other projects. Explicit JVM
# settings and runs with their own formatter get one VM as before.
short_checks() {
  case "$1" in
    # The long two-scope searches and eager order controls run only in full.
    test/step220_pg_meet_*|test/step223_pg_readers_*) [ "$TIER" != full ] ;;
    test/step57_*|test/step67_*|test/step75_registry_*|test/step81_*|test/step83_*|\
    test/step88_*|test/step89_*|test/step96_*|test/step105_*|test/step107_*|\
    test/step117_*|test/step127_*|test/step137_*|test/step138_*|test/step155_*|\
    test/step156_*|test/step183_*|test/step184_*|test/examples_distributed_*) return 1 ;;
    *) return 0 ;;
  esac
}

# One deadline for both batches. Run compile and test in one VM so that a
# Mix task called from a test cannot rebuild without debug information.
batch() (
  left=$((LIMIT - $(date +%s) + start))
  [ "$left" -gt 0 ] || { echo "no time left"; exit 142; }
  cd "$OUT/$name.dir/src" || exit 1
  set -- test --no-compile --no-deps-check "$@"
  case "$TIER" in
    fast|full) set -- "do" compile --no-deps-check --no-check-cwd + "$@" ;;
    *) mix compile --no-deps-check || exit 1 ;;
  esac
  TMPDIR="$OUT/$name.dir/tmp" MIX_TEST_PARTITION=$name \
    perl -e 'alarm shift; exec @ARGV or die $!' "$left" mix "$@"
)

# Only split plain fast and full runs. In particular keep a single
# invocation for custom formatters, line filters and explicit JVM options.
# shellcheck disable=SC2086
partition() {
  assigned=$(cat "$1") || return 1
  shift
  split=yes
  case "$TIER" in fast|full) ;; *) split=no ;; esac
  case "$#:$1" in 0:|2:--seed) ;; *) split=no ;; esac
  case "$assigned" in *:*) split=no ;; esac
  if [ "$split" = no ] || [ -n "${GLA_JAVA_OPTS+x}${GLA_CHECKS+x}" ]; then
    batch --exclude timing "$@" $assigned
    return
  fi
  short=""
  long=""
  for f in $assigned; do
    if short_checks "$f"; then short="$short $f"; else long="$long $f"; fi
  done
  result=0
  set -- --exclude timing "$@"
  if [ -n "$long" ]; then batch "$@" $long || result=$?; fi
  [ "$result" -ne 142 ] || return 142
  if [ -n "$short" ]; then
    GLA_JAVA_OPTS="-XX:TieredStopAtLevel=1$archive" batch "$@" $short || result=$?
  fi
  return "$result"
}

# mix test in a copy, stopped when the time of the whole run is over
# (with the JVMs it started, which the path of the copy names)
run() {
  name=$1
  shift
  began=$(date +%s)
  if [ "$name" = timing ]; then
    batch "$@"
  else
    partition "$@"
  fi >"$OUT/$name.log" 2>&1
  status=$?
  if [ "$status" -eq 142 ]; then
    pkill -9 -f "$OUT/$name.dir/"
    echo "cut off by LIMIT=$LIMIT" >>"$OUT/$name.log"
  fi
  echo "exit $status after $(($(date +%s) - began)) s" >>"$OUT/$name.log"
  return "$status"
}

pids=""
for list in "$OUT"/*.files; do
  [ -e "$list" ] || continue
  i=$(basename "$list" .files)
  (
    copy "$OUT/$i.dir" || { echo "no copy" >"$OUT/$i.log"; exit 1; }
    run "$i" "$list" "$@"
  ) &
  pids="$pids $!"
done
failed=0
for p in $pids; do wait "$p" || failed=1; done

# (--only wins over the tier's excludes, so a test of the full tier says
# `timing: :full`, and the fast tier takes only those with `:timing`)
timing=""
case "$TIER" in
  fast) only=timing:true tagged='tag[ (]:timing' ;;
  *) only=timing tagged='tag[ (](:timing|timing:)' ;;
esac
for f in $files; do
  grep -qE "$tagged" "${f%%:*}" && timing="$timing $f"
done
if [ -n "$timing" ]; then
  copy "$OUT/timing.dir"
  # shellcheck disable=SC2086
  run timing --only "$only" "$@" $timing || failed=1
fi

# (what was fetched and compiled for the first time is kept)
case "$TIER" in
  upstream*)
    mkdir -p _gla/upstream
    for d in "$OUT"/*.dir/src/_gla/upstream/*; do
      [ -d "$d" ] && [ ! -e "_gla/upstream/$(basename "$d")" ] && mv "$d" _gla/upstream/
    done
    ;;
esac

# The directories of failed runs would fill the disk; KEEP=1 keeps them.
[ -n "$KEEP" ] || rm -rf "$OUT"/*.dir

excluded=$(grep -hoE '[0-9]+ excluded' "$OUT"/*.log | awk '{n += $1} END {print n + 0}')
counts=$(awk -F, '$0 !~ /"\(module\)"$/ {if ($3 == "passed") p++; else f++}
  END {printf "%d passed, %d failed", p, f}' "$GLA_TIMES")
spread=$(sed -n 's/^exit .* after \([0-9]*\) s$/\1/p' "$OUT"/[0-9]*.log | sort -n |
  awk 'NR == 1 {a = $1} {b = $1} END {printf "%d-%d s", a, b}')
cut=""
[ -s "$GLA_TIMES" ] || { echo "no test ran" >&2; failed=1; }
grep -lE '^(cut off by LIMIT|no time left)' "$OUT"/*.log >/dev/null 2>&1 && cut=", CUT OFF"
echo "$counts, $excluded excluded$cut, $(($(date +%s) - start)) s (partitions $spread)"
exit $failed
}
