#!/usr/bin/env bash
#
# Smoke test: runs examples/imports-anywhere/main.js under node, compiles it with the jsn compiler
# given as the first argument, runs the executable and checks that it behaves exactly like node. Its
# imports stand between functions and after the entry call.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-imports-anywhere.sh <compiler>" >&2
  echo "Runs examples/imports-anywhere/main.js under node, compiles it with <compiler>," >&2
  echo "runs the executable and checks that it behaves exactly like node." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_smoke_test "$1" examples/imports-anywhere/main.js
