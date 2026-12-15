#!/usr/bin/env bash
#
# Smoke test: runs each .js file in examples/async/job-ordering and its subfolders with node v26,
# compiles it with the jsn compiler given as the first argument and runs the executable. The
# executable must give exactly node's standard output, standard error, order of lines with both
# streams in one file, and exit codes, also when every write to standard output fails. The examples
# cover the order the event loop runs work in: synchronous code first, then microtasks from
# promises, await and queueMicrotask, then timers by their delays, including timers set inside
# timers, intervals and cleared timers.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-async-job-ordering.sh <compiler>" >&2
  echo "Compiles each example in examples/async/job-ordering with <compiler>, runs it" >&2
  echo "and checks its output and exit code." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/async/job-ordering
