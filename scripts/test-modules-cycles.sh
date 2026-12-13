#!/usr/bin/env bash
#
# Smoke test: runs each .js file in examples/modules/cycles and its subfolders with node v24,
# compiles it with the jsn compiler given as the first argument and runs the executable. The
# executable must give exactly node's standard output, standard error, order of lines with both
# streams in one file, and exit codes, also when every write to standard output fails. The examples
# cover two modules that import each other: hoisted functions that work across the cycle before the
# other module runs, and let, const and class bindings that throw a ReferenceError until it has.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-modules-cycles.sh <compiler>" >&2
  echo "Compiles each example in examples/modules/cycles with <compiler>, runs it" >&2
  echo "and checks its output and exit code." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/modules/cycles
