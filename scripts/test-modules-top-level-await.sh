#!/usr/bin/env bash
#
# Smoke test: compiles each example in examples/modules/top-level-await with the jsn compiler given
# as the first argument, runs the executable and checks that it prints exactly what node printed
# for the example and exits with the same code. The examples cover a module with top-level await
# that two modules import, a module that runs while it waits, and an import() of a module whose
# top-level await rejects.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-modules-top-level-await.sh <compiler>" >&2
  echo "Compiles each example in examples/modules/top-level-await with <compiler>, runs it" >&2
  echo "and checks its output and exit code." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/modules/top-level-await
