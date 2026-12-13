#!/usr/bin/env bash
#
# Smoke test: runs examples/shared-module/main.js under node, compiles it with the jsn compiler
# given as the first argument, runs the executable and checks that it behaves exactly like node. One
# module is imported by three others and called from each.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-shared-module.sh <compiler>" >&2
  echo "Runs examples/shared-module/main.js under node, compiles it with <compiler>, runs the" >&2
  echo "executable and checks that it behaves exactly like node." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_smoke_test "$1" examples/shared-module/main.js
