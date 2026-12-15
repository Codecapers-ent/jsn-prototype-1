#!/usr/bin/env bash
#
# Smoke test: compiles each example in examples/async/await-positions with the jsn compiler given as the
# first argument, runs the executable and checks it against node v26 running the same example
# live: the same standard output, standard error, both streams in one file and exit code, also
# when every write to standard output fails. The examples cover await in a switch discriminant and case tests, throw await, new (await C)(), class extends (await base()), an awaited template tag, delete (await obj).x and a class's computed key.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-async-await-positions.sh <compiler>" >&2
  echo "Compiles each example in examples/async/await-positions with <compiler>, runs it" >&2
  echo "and checks it against node." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/async/await-positions
