#!/bin/sh
# The suite on the supported pairs of Elixir and OTP, on this machine
# (CI runs only a smoke check). Versions come from asdf.
#
#   scripts/matrix.sh                      GLA+ tests of HEAD on every pair
#   scripts/matrix.sh test/a_test.exs ...  only these files (or any `mix test` arguments)
#   PAIRS="1.19.7-otp-27:27.3.4.21" scripts/matrix.sh   only these pairs
#   JOBS=3 scripts/matrix.sh               pairs at a time (default 2)
#   LIMIT=600 scripts/matrix.sh            seconds per mix test (default 32400)
#
# Each pair gets its own worktree of HEAD, build and Mix home under
# ${GLA_MATRIX_DIR:-${TMPDIR:-/tmp}/gla_plus_matrix}; uncommitted changes
# are not tested. Logs are ELIXIR-OTP.log there. Exit status 1 if a pair failed.
# Keep all builds of a release on the same patch.
elixir19=1.19.7
elixir20=1.20.5
elixir21=1.21.0-rc.0
otp27=27.3.4.21
otp28=28.5.0.11
otp29=29.2.1
: "${PAIRS:=$elixir19-otp-27:$otp27 $elixir19-otp-28:$otp28 $elixir20-otp-27:$otp27 $elixir20-otp-28:$otp28 $elixir20-otp-29:$otp29 $elixir21-otp-29:$otp29}"
: "${JOBS:=2}"
: "${LIMIT:=32400}"
root=$(cd "$(dirname "$0")/.." && pwd) || exit 1
dir=${GLA_MATRIX_DIR:-${TMPDIR:-/tmp}/gla_plus_matrix}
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
  perl -e 'alarm shift; exec @ARGV or die $!' "$LIMIT" mix test --exclude upstream "$@"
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
  export MIX_ENV=test MIX_BUILD_ROOT=$dir/build_$name
  rm -rf "$MIX_BUILD_ROOT"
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
  line=$(grep -E "Result:|[0-9]+ tests?, " "$log" | tail -1)
  if [ "$(tail -1 "$log")" = "exit 0" ]; then
    echo "ok    $name  $line"
  else
    failed=1
    echo "FAIL  $name  $line  ($log)"
  fi
done
exit $failed
