#!/usr/bin/env bash
#
# Smoke test: compiles examples/functions.js with the jsn compiler given as the first argument,
# runs the executable and checks that the functions call each other in order.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-functions.sh <compiler>" >&2
  echo "Compiles examples/functions.js with <compiler>, runs the executable and checks its output." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_smoke_test "$1" examples/functions.js $'Start\nHello\n*waves*\nHello\n*waves*\nDone\n'
