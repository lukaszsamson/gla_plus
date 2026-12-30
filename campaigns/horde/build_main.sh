#!/bin/sh
# build_main.sh 28|29 SRC: the modules of the Horde in the directory SRC (a clone of its branch main)
# to $HORDE_OUT/main, with the dependencies of 0.10.0. Then
#   one.sh 28 named_down "$PWD/_gla/horde/28/main"
cd "$(dirname "$0")/../.." || exit 1
. campaigns/horde/env.sh "$1"
rm -rf "$HORDE_OUT/main" && mkdir -p "$HORDE_OUT/main"
set -- "$2"
src=$1
shift
for d in "$HORDE_OUT"/build/lib/*/ebin; do
  case $d in */horde/ebin) ;; *) set -- "$@" -pa "$d" ;; esac
done
find "$src/lib" -name '*.ex' -exec perl -e 'alarm 300; exec @ARGV or die $!' \
  elixirc "$@" -o "$HORDE_OUT/main" {} +
