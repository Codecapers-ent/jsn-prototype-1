#!/usr/bin/env bash
#
# Smoke test: compiles examples/import-cycle/main.js with the jsn compiler given as the first argument,
# runs the executable and checks that functions in two modules that import each other call
# across the cycle and print in order.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-import-cycle.sh <compiler>" >&2
  echo "Compiles examples/import-cycle/main.js with <compiler>, runs the executable and checks its output." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_smoke_test "$1" examples/import-cycle/main.js \
  $'main starts\nalpha in a.js calls beta in b.js\nbeta in b.js calls gamma in a.js\ngamma in a.js\nbeta is back\nalpha is back\nmain ends\n'
