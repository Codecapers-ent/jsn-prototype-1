#!/usr/bin/env bash
#
# Smoke test: compiles each example in examples/console-streams with the jsn compiler given as the
# first argument, runs the executable once with standard output and standard error in separate
# files and once with both in one file, and checks that each file holds exactly what node wrote for
# the example and that it exits with the same code. The examples mix log, info and debug on
# standard output with error, warn and failed asserts on standard error, inside groups, from
# timers and microtasks, and with console.table and console.dir.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-console-streams.sh <compiler>" >&2
  echo "Compiles each example in examples/console-streams with <compiler>, runs it" >&2
  echo "and checks its standard output, its standard error, their order and its exit code." >&2
  exit 2
fi

source "$(dirname "$0")/console-streams-lib.sh"
run_console_streams_smoke_tests "$1" examples/console-streams
