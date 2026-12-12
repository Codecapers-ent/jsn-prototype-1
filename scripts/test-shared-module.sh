#!/usr/bin/env bash
#
# Smoke test: compiles examples/shared-module/main.js with the jsn compiler given as the first argument,
# runs the executable and checks that one module imported by three others is called from each
# of them and prints in order.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-shared-module.sh <compiler>" >&2
  echo "Compiles examples/shared-module/main.js with <compiler>, runs the executable and checks its output." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_smoke_test "$1" examples/shared-module/main.js \
  $'left\ncommon, the one module three modules import\nright\ncommon, the one module three modules import\ncommon, the one module three modules import\n'
