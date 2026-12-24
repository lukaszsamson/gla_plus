#!/bin/sh
# The check before a push, for an ordinary change: formatting, warnings
# and the fast tier of the tests, on the working tree as it is.
#
#   scripts/check.sh                     everything above
#   scripts/check.sh test/a_test.exs ... only these files (or `mix test` options)
#   DIALYZER=1 scripts/check.sh          and dialyzer
#   TIER=full scripts/check.sh           the full tier (one pair of the matrix)
#   PARTS=4 scripts/check.sh             VMs (default: two for every three cores)
#   LIMIT=600 scripts/check.sh           seconds for the tests (default 1800,
#                                        full tier 7200)
#
# On Elixir 1.20 and OTP 28 as scripts/matrix.sh pins them, from asdf.
# The logs are in _gla/check. Exit status 1 if something failed.
cd "$(dirname "$0")/.." || exit 1
started=$(date +%s)
pin() { sed -n "s/^$1=//p" scripts/matrix.sh; }
elixir=$(pin elixir20)-otp-28
erlang=$(pin otp28)
elixir_dir=$(asdf where elixir "$elixir") || exit 1
erlang_dir=$(asdf where erlang "$erlang") || exit 1
export PATH="$elixir_dir/bin:$erlang_dir/bin:$PATH"
export ASDF_ELIXIR_VERSION="$elixir" ASDF_ERLANG_VERSION="$erlang"
export MIX_ENV=test
unset MIX_BUILD_ROOT MIX_BUILD_PATH
cores=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)
: "${PARTS:=$((cores * 2 / 3))}"
[ "$PARTS" -ge 1 ] || PARTS=1
: "${TIER:=fast}"
case "$TIER" in
  fast) : "${LIMIT:=1800}" ;;
  full) : "${LIMIT:=7200}" ;;
  *) echo "TIER is fast or full, not $TIER" >&2; exit 1 ;;
esac
export TIER PARTS LIMIT

fail() {
  echo "check.sh: $1 failed after $(($(date +%s) - started)) s" >&2
  exit 1
}

mix format --check-formatted || fail format
mix compile --warnings-as-errors || fail compile
# (lib alone: the support files of the tests call projects that are not in the PLT)
if [ -n "$DIALYZER" ]; then MIX_ENV=dev mix dialyzer || fail dialyzer; fi
OUT=$(pwd -P)/_gla/check scripts/partitions.sh "$@" || fail "$TIER tier (logs in _gla/check)"
echo "check.sh: ok in $(($(date +%s) - started)) s"
