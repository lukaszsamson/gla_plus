#!/bin/sh
# The large explorations (the tests tagged :slow), which no other run
# includes. Three hours at most.
cd "$(dirname "$0")/.." || exit 1
perl -e 'alarm 10800; exec @ARGV' mix test --only slow "$@"
