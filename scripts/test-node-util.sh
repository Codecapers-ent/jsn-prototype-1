#!/usr/bin/env bash
#
# Smoke test: runs each .js file in examples/node/util and its subfolders with node v26, compiles it
# with the jsn compiler given as the first argument and runs the executable. The executable must
# give exactly node's standard output, standard error, order of lines with both streams in one file,
# and exit codes, also when every write to standard output fails. The examples cover node:util and
# node:util/types: format, inspect with its depth option and a custom inspect method, util.types,
# promisify, callbackify, debuglog, deep equality, MIMEType, parseArgs, diff and the smaller
# helpers.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-node-util.sh <compiler>" >&2
  echo "Compiles each example in examples/node/util with <compiler>, runs it" >&2
  echo "and checks its output and exit code." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"

#
# examples/node/util/debuglog.js checks util.debuglog for sections NODE_DEBUG names and
# sections it does not. No section of node's own matches these names.
#
export NODE_DEBUG=jsnexample,jsnwild*
run_example_folder_smoke_tests "$1" examples/node/util
