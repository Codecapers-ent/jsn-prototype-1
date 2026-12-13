#!/usr/bin/env bash
#
# Smoke test: compiles each example in examples/async/no-async-iterator-helpers with the jsn compiler given as the
# first argument, runs the executable and checks it against node v24 running the same example
# live: the same standard output, standard error, both streams in one file and exit code, also
# when every write to standard output fails. The examples cover the async iterator helpers that ES2025 does not have: no global AsyncIterator, no map, filter or take on an async generator, and Iterator.from wrapping an async generator as a sync iterator.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-async-no-async-iterator-helpers.sh <compiler>" >&2
  echo "Compiles each example in examples/async/no-async-iterator-helpers with <compiler>, runs it" >&2
  echo "and checks it against node." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/async/no-async-iterator-helpers
