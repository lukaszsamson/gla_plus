#!/bin/sh
# The GLA+ tests on the supported pairs of Elixir and OTP, on this machine
# (CI runs only a smoke check). Versions come from asdf. The tests of
# other projects' code are not part of this: scripts/upstream.sh.
#
#   scripts/matrix.sh                      the full tier of HEAD on every pair
#   scripts/matrix.sh test/a_test.exs ...  only these files (or `mix test` options)
#   scripts/matrix.sh --shard 1/2          one of two hosts (also run 2/2)
#   TIER=fast scripts/matrix.sh            the fast tier (what `mix test` runs)
#   PAIRS="1.19.7-otp-27:27.3.4.21" scripts/matrix.sh   only these pairs
#   PARTS=4 scripts/matrix.sh              VMs for each pair (default: two for
#                                          every three cores, over JOBS)
#   JOBS=3 scripts/matrix.sh               pairs at a time (default 1)
#   LIMIT=600 scripts/matrix.sh            seconds for the tests of a pair
#                                          (default 7200, fast tier 1800)
#
# Each pair gets its own worktree of HEAD and Mix home under
# ${GLA_MATRIX_DIR:-${TMPDIR:-/tmp}/gla_plus_matrix}; uncommitted changes
# are not tested. There, ELIXIR-OTP.log has the build and the summary, and
# ELIXIR-OTP/ the log of each partition and the times of the tests
# (scripts/partitions.sh). Exit status 1 if a pair failed.
# One pair for each Elixir series, with the newest OTP it is meant for;
# the latest patch of both. Keep all builds of a release on the same patch.
elixir19=1.19.7
elixir20=1.20.5
elixir21=1.21.0-rc.0
otp27=27.3.4.21
otp28=28.5.0.11
otp29=29.2.1
: "${PAIRS:=$elixir19-otp-27:$otp27 $elixir20-otp-28:$otp28 $elixir21-otp-29:$otp29}"
: "${TIER:=full}"
: "${JOBS:=1}"
cores=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)
: "${PARTS:=$((cores * 2 / 3 / JOBS))}"
[ "$PARTS" -ge 1 ] || PARTS=1
case "$TIER" in
  fast) : "${LIMIT:=1800}" ;;
  full) : "${LIMIT:=7200}" ;;
  *) echo "TIER is fast or full, not $TIER" >&2; exit 1 ;;
esac
export TIER PARTS LIMIT
root=$(cd "$(dirname "$0")/.." && pwd) || exit 1
dir=${GLA_MATRIX_DIR:-${TMPDIR:-/tmp}/gla_plus_matrix}
label=""
if [ "$1" = --shard ]; then
  if [ "$#" -ne 2 ] || ! printf '%s\n' "$2" | grep -Eq '^[1-9][0-9]*/[1-9][0-9]*$' ||
     ! [ "${2%/*}" -le "${2#*/}" ]; then
    echo "use scripts/matrix.sh --shard INDEX/COUNT, starting at 1" >&2
    exit 1
  fi
  label="shard $2 "
  dir=$dir/shard-${2%/*}-of-${2#*/}
fi
mkdir -p "$dir" || exit 1
# (physical path: the build links to priv by a relative path)
dir=$(cd "$dir" && pwd -P) || exit 1

run_tests() {
  # A system erl or mix may come before the asdf shims on PATH.
  elixir_dir=$(asdf where elixir "$elixir") || return 1
  erlang_dir=$(asdf where erlang "$erlang") || return 1
  export PATH="$elixir_dir/bin:$erlang_dir/bin:$PATH"
  elixir -e '
    release = to_string(:erlang.system_info(:otp_release))
    file = Path.join([to_string(:code.root_dir()), "releases", release, "OTP_VERSION"])
    otp = String.trim(File.read!(file))
    build = System.build_info()
    actual = "#{build.version}-otp-#{build.otp_release}:#{otp}"
    IO.puts(actual)
    [expected] = System.argv()
    if actual != expected, do: raise("expected #{expected}, got #{actual}")
  ' "$elixir:$erlang" || return 1
  git log --oneline -1
  mix local.hex --force --if-missing || return 1
  mix local.rebar --force --if-missing || return 1
  mix compile || return 1
  OUT=$dir/$name scripts/partitions.sh "$@"
}

cell() {
  elixir=${1%%:*}
  erlang=${1##*:}
  shift
  name=$elixir-$erlang
  wt=$dir/wt_$name
  log=$dir/$name.log
  : >"$log" || return 1
  cd "$root" || return 1
  git worktree remove --force "$wt" 2>/dev/null
  rm -rf "$wt"
  git worktree add -f --detach "$wt" HEAD >/dev/null 2>&1 || { echo "no worktree" >"$log"; return 1; }
  cd "$wt" || return 1
  ln -sfn "$root/deps" deps
  export ASDF_ELIXIR_VERSION=$elixir ASDF_ERLANG_VERSION=$erlang
  export MIX_ENV=test
  unset MIX_BUILD_ROOT MIX_BUILD_PATH
  # An archive compiled for a newer OTP may not load on the older one.
  export MIX_HOME=$dir/mix_$name
  run_tests "$@" >"$log" 2>&1
  status=$?
  echo "exit $status" >>"$log"
  cd "$root" && git worktree remove --force "$wt" 2>/dev/null
  return $status
}

for pair in $PAIRS; do
  case "$pair" in
    */*|*:*:*) echo "Invalid version pair: $pair" >&2; exit 1 ;;
    ?*:?*) ;;
    *) echo "Expected ELIXIR:OTP, got $pair" >&2; exit 1 ;;
  esac
done

failed=0
running=0
pids=""
for pair in $PAIRS; do
  cell "$pair" "$@" &
  pids="$pids $!"
  running=$((running + 1))
  if [ "$running" -ge "$JOBS" ]; then
    for p in $pids; do wait "$p" || failed=1; done
    running=0
    pids=""
  fi
done
for p in $pids; do wait "$p" || failed=1; done

for pair in $PAIRS; do
  name=${pair%%:*}-${pair##*:}
  log=$dir/$name.log
  line=$(grep -E "^[0-9]+ passed, " "$log" | tail -1)
  if [ "$(tail -1 "$log")" = "exit 0" ]; then
    echo "ok    ${label}$name  $line"
  else
    failed=1
    echo "FAIL  ${label}$name  $line  ($log, $dir/$name/)"
  fi
done
exit $failed
