#!/usr/bin/env bash
#
# Smoke test: compiles examples/imports-anywhere/main.js with the jsn compiler given as the first
# argument, runs the executable and checks that functions imported between other functions and
# after the entry call run in order.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-imports-anywhere.sh <compiler>" >&2
  echo "Compiles examples/imports-anywhere/main.js with <compiler>, runs the executable and checks its output." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_smoke_test "$1" examples/imports-anywhere/main.js \
  $'First\nSecond\nImports can go anywhere!\nThird\n'
