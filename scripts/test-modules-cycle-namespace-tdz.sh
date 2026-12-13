#!/usr/bin/env bash
#
# Smoke test: checks each example in examples/modules/cycle-namespace-tdz against node, live. node
# v24 runs the example, the jsn compiler given as the first argument compiles it and the executable
# runs, and the two must give the same standard output, standard error, both streams in one file and
# exit code, also when every write to standard output fails. The examples cover the namespace object
# of a module read inside a cycle of imports before that module has run.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-modules-cycle-namespace-tdz.sh <compiler>" >&2
  echo "Compiles each example in examples/modules/cycle-namespace-tdz with <compiler>, runs it" >&2
  echo "and checks that it behaves exactly like node." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/modules/cycle-namespace-tdz
