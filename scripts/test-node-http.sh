#!/usr/bin/env bash
#
# Smoke test: runs each .js file in examples/node/http and its subfolders with node v26,
# compiles it with the jsn compiler given as the first argument and runs the executable. The
# executable must give exactly node's standard output, standard error, order of lines with both
# streams in one file, and exit codes, also when every write to standard output fails. The
# examples cover node:http: METHODS and STATUS_CODES, header validation, outgoing header
# handling, a server and client exchanging a chunked request with trailers, keep-alive
# connection reuse and queueing through an agent, Expect: 100-continue, errors, and raw
# TCP peers on both sides, printed as values that stay the same on every system.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-node-http.sh <compiler>" >&2
  echo "Compiles each example in examples/node/http with <compiler>, runs it" >&2
  echo "and checks its output and exit code." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/node/http
