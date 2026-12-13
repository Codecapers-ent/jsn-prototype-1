#!/usr/bin/env bash
#
# Smoke test: runs examples/hello.js under node, compiles it with the jsn compiler given as the
# first argument, runs the executable and checks that it behaves exactly like node. The example
# prints Hello, world!.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-hello-world.sh <compiler>" >&2
  echo "Runs examples/hello.js under node, compiles it with <compiler>, runs the" >&2
  echo "executable and checks that it behaves exactly like node." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_smoke_test "$1" examples/hello.js
