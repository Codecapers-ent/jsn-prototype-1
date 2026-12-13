#!/usr/bin/env bash
#
# Smoke test: compiles each example in examples/modules/nested-folders with the jsn compiler given
# as the first argument, runs the executable and checks that it prints exactly what node printed
# for the example and exits with the same code. The examples cover a small app split across nested
# folders whose modules import each other with ./, ../ and longer paths.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-modules-nested-folders.sh <compiler>" >&2
  echo "Compiles each example in examples/modules/nested-folders with <compiler>, runs it" >&2
  echo "and checks its output and exit code." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/modules/nested-folders
