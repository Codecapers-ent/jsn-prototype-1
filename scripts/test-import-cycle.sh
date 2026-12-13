#!/usr/bin/env bash
#
# Smoke test: runs examples/import-cycle/main.js under node, compiles it with the jsn compiler given
# as the first argument, runs the executable and checks that it behaves exactly like node. Two of
# its modules import each other and call across the cycle.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-import-cycle.sh <compiler>" >&2
  echo "Runs examples/import-cycle/main.js under node, compiles it with <compiler>, runs the" >&2
  echo "executable and checks that it behaves exactly like node." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_smoke_test "$1" examples/import-cycle/main.js
