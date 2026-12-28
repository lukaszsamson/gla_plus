#!/bin/sh
set -eu
cd "$(dirname "$0")"
dir=$(mktemp -d)
trap 'rm -f "$dir/gla_loader_sample.beam"; rmdir "$dir"' EXIT
erlc -o "$dir" gla_loader_sample.erl
for mode in success retry failure; do
    elixir -pa "$dir" beam.exs "$mode"
done
