#!/usr/bin/env bash
#
# Smoke test: runs each example in examples/console-streams under node, compiles it with the jsn
# compiler given as the first argument, runs the executable and checks that it behaves exactly like
# node: the same standard output, the same standard error, the same order of their lines in one
# file and the same exit codes. The examples mix log, info and debug on standard output with error,
# warn and failed asserts on standard error, inside groups, from timers and microtasks, and with
# console.table and console.dir.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-console-streams.sh <compiler>" >&2
  echo "Runs each example in examples/console-streams under node, compiles it with" >&2
  echo "<compiler>, runs the executable and checks that it behaves exactly like node." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/console-streams
