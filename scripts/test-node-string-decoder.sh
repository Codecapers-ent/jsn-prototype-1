#!/usr/bin/env bash
#
# Smoke test: runs each .js file in examples/node/string-decoder and its subfolders with node
# v26, compiles it with the jsn compiler given as the first argument and runs the executable. The
# executable must give exactly node's standard output, standard error, order of lines with both
# streams in one file, and exit codes, also when every write to standard output fails. The
# examples cover node:string_decoder: characters split across chunks in UTF-8 and UTF-16, base64
# in groups of three bytes, the single-byte encodings, end(), lastChar, lastNeed and lastTotal,
# and the errors node throws.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-node-string-decoder.sh <compiler>" >&2
  echo "Compiles each example in examples/node/string-decoder with <compiler>, runs it" >&2
  echo "and checks its output and exit code." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/node/string-decoder
