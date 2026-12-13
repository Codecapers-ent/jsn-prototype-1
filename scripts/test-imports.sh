#!/usr/bin/env bash
#
# Smoke test: runs examples/imports/main.js under node, compiles it with the jsn compiler given as
# the first argument, runs the executable and checks that it behaves exactly like node. It imports
# functions from greetings.js and parting/farewells.js.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-imports.sh <compiler>" >&2
  echo "Runs examples/imports/main.js under node, compiles it with <compiler>, runs the" >&2
  echo "executable and checks that it behaves exactly like node." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_smoke_test "$1" examples/imports/main.js
