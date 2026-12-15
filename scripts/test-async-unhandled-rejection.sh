#!/usr/bin/env bash
#
# Smoke test: runs each .js file in examples/async/unhandled-rejection and its subfolders with node
# v26, compiles it with the jsn compiler given as the first argument and runs the executable. The
# executable must give exactly node's standard output, standard error, order of lines with both
# streams in one file, and exit codes, also when every write to standard output fails. The examples
# cover programs that end with exit code 1 at an unhandled rejection or an uncaught throw, after
# printing what ran before it, and one whose rejections are handled in time and that exits with code
# 0.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-async-unhandled-rejection.sh <compiler>" >&2
  echo "Compiles each example in examples/async/unhandled-rejection with <compiler>, runs it" >&2
  echo "and checks its output and exit code." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/async/unhandled-rejection
