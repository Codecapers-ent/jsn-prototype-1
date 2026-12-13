#!/usr/bin/env bash
#
# Smoke test: compiles each example in examples/builtins/console that has a .all file beside it
# with the jsn compiler given as the first argument, runs the executable once with standard output
# and standard error in separate files and once with both in one file, and checks that each file
# holds exactly what node wrote for the example and that it exits with the same code. The
# examples there are checked on standard output alone by test-builtins-console.sh; this test also
# checks what they write to standard error and where those lines fall among the others.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-console-streams-existing.sh <compiler>" >&2
  echo "Compiles each example in examples/builtins/console that has a .all file with" >&2
  echo "<compiler>, runs it and checks its standard output, its standard error, their" >&2
  echo "order and its exit code." >&2
  exit 2
fi

source "$(dirname "$0")/console-streams-lib.sh"
run_console_streams_smoke_tests "$1" examples/builtins/console
