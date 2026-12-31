#!/usr/bin/env bash
#
# Smoke test: runs each example in examples/modules/dynamic-import-errors with node v26 and compiles
# it with the jsn compiler given as the first argument, runs the executable and checks that it
# behaves exactly like node: the same standard output, standard error, order of lines across the
# two, and exit codes. The examples cover import() calls that reject: a module that fails to load
# or link, a specifier that names nothing, a source phase import, a specifier whose conversion to a
# string throws, and import attributes that V8 or node's loader refuses.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-modules-dynamic-import-errors.sh <compiler>" >&2
  echo "Compiles each example in examples/modules/dynamic-import-errors with <compiler>," >&2
  echo "runs it and checks that it behaves exactly like node v26." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/modules/dynamic-import-errors
