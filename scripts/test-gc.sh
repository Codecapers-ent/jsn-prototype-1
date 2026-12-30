#!/usr/bin/env bash
#
# Smoke test: runs each .js file in examples/gc with node v26, compiles it with the jsn compiler
# given as the first argument and runs the executable, which must give exactly node's output and
# exit code. The examples hold every kind of value that holds others across many collections, so
# a holder whose values the collector frees shows, above all with the stress version of jsn
# (scripts/check-gc-stress.sh).
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-gc.sh <compiler>" >&2
  echo "Compiles each example in examples/gc with <compiler>, runs it" >&2
  echo "and checks its output and exit code." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/gc
