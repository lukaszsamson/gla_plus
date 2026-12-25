#!/bin/sh
# run.sh SCENARIO.exs [LIMIT_SECONDS] [mix gla.check options]
# One scenario on Elixir 1.20.5 / OTP 28 with a hard limit.
cd "$(dirname "$0")/../.." || exit 1
scenario=$1; limit=${2:-300}; shift; [ $# -gt 0 ] && shift
PATH="$(asdf where elixir 1.20.5-otp-28)/bin:$(asdf where erlang 28.5.0.11)/bin:$PATH"
export PATH MIX_ENV=test
export MIX_DEPS_PATH=${MIX_DEPS_PATH:-/Users/lukaszsamson/claude_fun/gla_plus/deps}
TMPDIR=$(mktemp -d); export TMPDIR
start=$(date +%s)
perl -e 'alarm shift; exec @ARGV' "$limit" mix gla.check "$scenario" "$@"
code=$?
echo "exit $code after $(( $(date +%s) - start )) s"
