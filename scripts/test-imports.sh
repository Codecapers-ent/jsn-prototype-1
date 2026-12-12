#!/usr/bin/env bash
#
# Smoke test: compiles examples/imports/main.js with the jsn compiler given as the first argument,
# runs the executable and checks that the functions it imports from examples/imports/greetings.js
# and examples/imports/parting/farewells.js run in order.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-imports.sh <compiler>" >&2
  echo "Compiles examples/imports/main.js with <compiler>, runs the executable and checks its output." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_smoke_test "$1" examples/imports/main.js \
  $'Hello from greetings.js\n:)\nGoodbye from parting/farewells.js\nHello from greetings.js\n:)\nSigning off\n'
