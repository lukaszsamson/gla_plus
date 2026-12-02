#!/bin/sh
# The suite on the supported pairs of Elixir and OTP, on this machine
# (CI runs only a smoke check). Versions come from asdf.
#
#   scripts/matrix.sh                      the default suite of HEAD on every pair
#   scripts/matrix.sh test/a_test.exs ...  only these files (or any `mix test` arguments)
#   PAIRS="1.19.4-otp-27:27.3.4.6" scripts/matrix.sh    only these pairs
#   JOBS=3 scripts/matrix.sh               pairs at a time (default 2)
#   LIMIT=9000 scripts/matrix.sh           seconds a pair may take (default 9000)
#
# Each pair gets its own worktree of HEAD and its own build, under
# ${GLA_MATRIX_DIR:-${TMPDIR:-/tmp}/gla_plus_matrix}; uncommitted changes
# are not tested. Logs are NAME.log there. Exit status 1 if a pair failed.
: "${PAIRS:=1.19.4-otp-27:27.3.4.6 1.19.7-otp-28:28.5.0.8 1.20.4-otp-27:27.3.4.6 1.20.5-otp-28:28.5.0.8 1.20.4-otp-29:29.1.1 1.21.0-rc.0-otp-29:29.1.1}"
: "${JOBS:=2}"
: "${LIMIT:=9000}"
root=$(cd "$(dirname "$0")/.." && pwd)
dir=${GLA_MATRIX_DIR:-${TMPDIR:-/tmp}/gla_plus_matrix}
mkdir -p "$dir"
# (physical path: the build links to priv by a relative path)
dir=$(cd "$dir" && pwd -P)

cell() {
  elixir=${1%%:*}
  erlang=${1##*:}
  shift
  name=$elixir
  wt=$dir/wt_$name
  log=$dir/$name.log
  cd "$root" || exit 1
  git worktree remove --force "$wt" 2>/dev/null
  rm -rf "$wt"
  git worktree add -f --detach "$wt" HEAD >/dev/null 2>&1 || { echo "no worktree" >"$log"; return 1; }
  cd "$wt" || return 1
  ln -sfn "$root/deps" deps
  export ASDF_ELIXIR_VERSION=$elixir ASDF_ERLANG_VERSION=$erlang
  export MIX_ENV=test MIX_BUILD_ROOT=$dir/build_$name
  rm -rf "$MIX_BUILD_ROOT"
  { elixir --version; git log --oneline -1; } >"$log" 2>&1
  { mix local.hex --force --if-missing && mix local.rebar --force --if-missing; } >>"$log" 2>&1
  perl -e 'alarm shift; exec @ARGV' "$LIMIT" mix test "$@" >>"$log" 2>&1
  status=$?
  echo "exit $status" >>"$log"
  cd "$root" && git worktree remove --force "$wt" 2>/dev/null
  return $status
}

running=0
pids=""
for pair in $PAIRS; do
  cell "$pair" "$@" &
  pids="$pids $!"
  running=$((running + 1))
  if [ "$running" -ge "$JOBS" ]; then
    for p in $pids; do wait "$p"; done
    running=0
    pids=""
  fi
done
for p in $pids; do wait "$p"; done

failed=0
for pair in $PAIRS; do
  name=${pair%%:*}
  log=$dir/$name.log
  line=$(grep -E "Result:|[0-9]+ tests?, " "$log" | tail -1)
  if grep -q "^exit 0$" "$log"; then
    echo "ok    $name  $line"
  else
    failed=1
    echo "FAIL  $name  $line  ($log)"
  fi
done
exit $failed
