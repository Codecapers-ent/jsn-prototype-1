#!/usr/bin/env bash
#
# Smoke test: compiles examples/call-chain/main.js with the jsn compiler given as the first argument,
# runs the executable and checks that a chain of calls through three imported modules prints
# in order on the way in and again on the way back out.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-call-chain.sh <compiler>" >&2
  echo "Compiles examples/call-chain/main.js with <compiler>, runs the executable and checks its output." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_smoke_test "$1" examples/call-chain/main.js \
  $'main before one\none before two\ntwo before three\nthree, the deepest call\ntwo after three\none after two\none\'s helper\nmain after one\n'
