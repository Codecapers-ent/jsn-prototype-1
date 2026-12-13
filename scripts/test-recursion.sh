#!/usr/bin/env bash
#
# Smoke test: runs examples/recursion.js under node, compiles it with the jsn compiler given as the
# first argument, runs the executable and checks that it behaves exactly like node. ping and pong
# call each other until the stack runs out, so this test fails for now: node throws a RangeError
# after a different number of lines than the executable prints before its stack overflows.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-recursion.sh <compiler>" >&2
  echo "Runs examples/recursion.js under node, compiles it with <compiler>, runs the" >&2
  echo "executable and checks that it behaves exactly like node." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_smoke_test "$1" examples/recursion.js
