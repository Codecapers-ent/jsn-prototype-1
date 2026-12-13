#!/usr/bin/env bash
#
# Smoke test: runs each example in examples/modules/dynamic-import-errors with node v24 and compiles
# it with the jsn compiler given as the first argument, runs the executable and checks that it
# behaves exactly like node: the same standard output, standard error, order of lines across the
# two, and exit codes. The examples cover import() calls that reject: a module that fails to link
# because it imports a name its dependency does not export, a specifier whose conversion to a string
# throws, and wrong import attributes for a JSON module.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-modules-dynamic-import-errors.sh <compiler>" >&2
  echo "Compiles each example in examples/modules/dynamic-import-errors with <compiler>," >&2
  echo "runs it and checks that it behaves exactly like node v24." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/modules/dynamic-import-errors
