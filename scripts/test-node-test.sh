#!/usr/bin/env bash
#
# Smoke test: runs each .js file in examples/node/test with node v26,
# compiles it with the jsn compiler given as the first argument and runs
# the executable, in both the spec reporter form node uses by default and
# the tap form. Node selects tap with --test-reporter=tap; a compiled
# program cannot receive node's flags, so jsn selects it with the
# NODE_TEST_REPORTER environment variable instead. The reporter lines
# carry durations, which differ on every run, so both outputs have their
# durations normalised before they are compared. Everything else must
# match exactly: standard output, standard error and exit codes.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-node-test.sh <compiler>" >&2
  echo "Compiles each example in examples/node/test with <compiler>, runs it" >&2
  echo "and checks its output and exit code against node." >&2
  exit 2
fi

compiler=$1
work_directory=$(mktemp -d)
trap 'rm -rf "$work_directory"' EXIT

normalise() {
  sed -E \
    -e 's/\([0-9.]+ms\)/(duration)/g' \
    -e 's/duration_ms:? [0-9.]+/duration_ms duration/g' \
    "$1"
}

failed=0
for example in examples/node/test/*.js; do
  name=$(basename "$example")
  "$compiler" "$example" "$work_directory/example" > /dev/null
  for reporter in spec tap; do
    node_status=0
    if [ "$reporter" = tap ]; then
      node --test-reporter=tap "$example" \
        > "$work_directory/node.txt" 2>&1 || node_status=$?
    else
      node "$example" > "$work_directory/node.txt" 2>&1 || node_status=$?
    fi
    jsn_status=0
    NODE_TEST_REPORTER=$reporter "$work_directory/example" \
      > "$work_directory/jsn.txt" 2>&1 || jsn_status=$?
    normalise "$work_directory/node.txt" \
      > "$work_directory/node-normalised.txt"
    normalise "$work_directory/jsn.txt" \
      > "$work_directory/jsn-normalised.txt"
    if [ "$node_status" -ne "$jsn_status" ]; then
      echo "FAIL: $name ($reporter) exit code node $node_status jsn $jsn_status"
      failed=$((failed + 1))
    elif ! diff -u "$work_directory/node-normalised.txt" \
        "$work_directory/jsn-normalised.txt" > "$work_directory/diff.txt"; then
      echo "FAIL: $name ($reporter)"
      cat "$work_directory/diff.txt"
      failed=$((failed + 1))
    else
      echo "PASS: $name ($reporter)"
    fi
  done
done

if [ "$failed" -ne 0 ]; then
  echo "FAIL: $failed node:test example runs differ from node."
  exit 1
fi
echo "PASS: Every node:test example behaves like node."
