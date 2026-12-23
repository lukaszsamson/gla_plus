#!/bin/sh
# Checks of other projects' code (tests tagged :upstream), at the commits
# pinned in test/support/upstream.ex and mix.exs. They are evidence for
# what the guides say about those projects; they do not test GLA+ and are
# not a gate for a push or a release. Run them by choice.
#
#   scripts/upstream.sh                     all, with the slow ones: many hours
#   SLOW=0 scripts/upstream.sh              without the slow ones
#   scripts/upstream.sh test/a_test.exs ... only these files (or `mix test` options)
#   PARTS=4 scripts/upstream.sh             VMs (default: one for every two
#                                           cores; the models are large)
#   LIMIT=600 scripts/upstream.sh           seconds for the whole run (default
#                                           86400, without the slow ones 14400)
#
# It uses the Elixir and OTP on the path and the working tree as it is.
# The projects are fetched on first use into _gla/upstream; the logs are in
# _gla/upstream_run. The slow ones one group at a time, each with a limit of
# its own: scripts/slow.sh. Exit status 1 if a test failed.
cd "$(dirname "$0")/.." || exit 1
cores=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)
: "${PARTS:=$((cores / 2))}"
[ "$PARTS" -ge 1 ] || PARTS=1
if [ "$SLOW" = 0 ]; then
  TIER=upstream-default
  : "${LIMIT:=14400}"
else
  TIER=upstream
  : "${LIMIT:=86400}"
fi
export TIER PARTS LIMIT MIX_ENV=test
unset MIX_BUILD_ROOT MIX_BUILD_PATH
mix compile || exit 1
OUT=$(pwd -P)/_gla/upstream_run scripts/partitions.sh "$@"
