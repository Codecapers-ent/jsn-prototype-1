#!/usr/bin/env bash
#
# Smoke test of the parser's errors, checked against node live: every
# examples/syntax-errors/*.js file holds one syntax error, and for each it runs
# `node --check --experimental-default-type=module` and `<compiler> --parse`. Both must reject the
# file, and the line node reports, at the end of the first line of its standard error, must be the
# line in jsn's error, `examples/syntax-errors/<name>.js:<line>:<column>: <message>`. No stored
# error is read. A file that node accepts fails too, since then node cannot confirm the error. It
# runs from the repository root with relative paths, so it runs the same under Git Bash on Windows.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-syntax-errors.sh <compiler>" >&2
  echo "Checks every examples/syntax-errors/*.js file with 'node --check' and" >&2
  echo "'<compiler> --parse': both must reject it on the same line." >&2
  exit 2
fi
compiler=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
cd "$(dirname "$0")/.."
source scripts/smoke-test-lib.sh
smoke_test_require_node || exit 1
mkdir -p tmp
work_directory=$(mktemp -d tmp/test-syntax-errors.XXXXXX)
trap 'rm -rf "$work_directory"' EXIT

failed_count=0
passed_count=0
node_accepted=()
for source in examples/syntax-errors/*.js; do
  name=$(basename "$source" .js)
  node_errors="$work_directory/$name.node.errors"
  jsn_errors="$work_directory/$name.jsn.errors"
  set +e
  node --check --experimental-default-type=module "$source" > /dev/null 2> "$node_errors"
  node_exit_code=$?
  "$compiler" --parse "$source" > /dev/null 2> "$jsn_errors"
  jsn_exit_code=$?
  set -e
  if [ "$node_exit_code" -eq 0 ]; then
    echo "FAIL: node accepts $source, so it cannot confirm the example's error." >&2
    node_accepted+=("$source")
    failed_count=$((failed_count + 1))
    continue
  fi
  if [ "$jsn_exit_code" -ne 1 ]; then
    echo "FAIL: '--parse $source' exited with code $jsn_exit_code instead of 1. Node's error:" >&2
    cat "$node_errors" >&2
    echo "jsn's errors:" >&2
    cat "$jsn_errors" >&2
    failed_count=$((failed_count + 1))
    continue
  fi
  node_line=$(sed -n '1s/.*:\([0-9][0-9]*\)$/\1/p' "$node_errors")
  jsn_line=$(sed -n "1s|^$source:\\([0-9][0-9]*\\):[0-9][0-9]*: .*|\\1|p" "$jsn_errors")
  if [ -z "$node_line" ] || [ -z "$jsn_line" ] || [ "$node_line" != "$jsn_line" ]; then
    echo "FAIL: node and '--parse' put the error in $source on different lines" \
      "(node: ${node_line:-none}, jsn: ${jsn_line:-none}). Node's error:" >&2
    cat "$node_errors" >&2
    echo "jsn's error:" >&2
    cat "$jsn_errors" >&2
    failed_count=$((failed_count + 1))
    continue
  fi
  passed_count=$((passed_count + 1))
done

if [ "${#node_accepted[@]}" -ne 0 ]; then
  echo "FAIL: node v$smoke_test_node_major_version accepts these ${#node_accepted[@]} examples," \
    "so their errors are not checked against node:" >&2
  printf '  %s\n' "${node_accepted[@]}" >&2
fi
if [ "$failed_count" -ne 0 ]; then
  echo "FAIL: $failed_count of the $((failed_count + passed_count)) examples in" \
    "examples/syntax-errors were not rejected by both node and jsn on the same line." >&2
  exit 1
fi
echo "PASS: node and jsn rejected every one of the $passed_count examples in" \
  "examples/syntax-errors on the same line."
