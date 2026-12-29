#!/bin/sh
# build.sh 28|29: GLA+ and, from hex with the hashes of project/mix.lock, Horde.
set -e
cd "$(dirname "$0")/../.." || exit 1
. campaigns/horde/env.sh "$1"
mkdir -p "$HORDE_OUT"
(cd campaigns/horde/project &&
  MIX_ENV=prod MIX_DEPS_PATH="$HORDE_OUT/deps" MIX_BUILD_PATH="$HORDE_OUT/build" \
    sh -c 'mix deps.get --check-locked && mix deps.compile') >"$HORDE_OUT/build.log" 2>&1 ||
  { tail -20 "$HORDE_OUT/build.log" >&2; exit 1; }
MIX_ENV=test MIX_BUILD_PATH="$HORDE_OUT/gla_build" mix compile >>"$HORDE_OUT/build.log" 2>&1 ||
  { tail -20 "$HORDE_OUT/build.log" >&2; exit 1; }
