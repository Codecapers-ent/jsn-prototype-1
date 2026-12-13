#!/usr/bin/env bash
#
# Smoke test: compiles each example in examples/programs/inventory with the jsn compiler given as
# the first argument, runs the executable and checks that it prints exactly what node printed for
# the example and exits with the same code. The examples cover an inventory whose product records
# are Proxies that check every change, with an audit log through a Proxy of each method.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-programs-inventory.sh <compiler>" >&2
  echo "Compiles each example in examples/programs/inventory with <compiler>, runs it" >&2
  echo "and checks its output and exit code." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/programs/inventory
