#!/usr/bin/env bash
#
# Smoke test: compiles examples/recursion.js with the jsn compiler given as the first argument and
# runs the executable with a 1 MiB stack size limit. ping and pong call each other until the stack
# runs out, so the test checks that the executable printed its first line and then ping and pong
# in turn, many times, and that the kernel ended it with SIGSEGV.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-recursion.sh <compiler>" >&2
  echo "Compiles examples/recursion.js with <compiler>, runs the executable and checks it recurses until the stack runs out." >&2
  exit 2
fi
example=examples/recursion.js

source "$(dirname "$0")/smoke-test-lib.sh"
smoke_test_compile "$1" "$example"

#
# The limit keeps the run short and the same on every machine, whatever limit the shell has.
#
output_file="$smoke_test_work_directory/output.txt"
set +e
#
# The braces send the shell's own "Segmentation fault" notice to /dev/null, since the crash is
# what the test expects.
#
{ (ulimit -s 1024 && exec "$smoke_test_executable") > "$output_file"; } 2> /dev/null
exit_code=$?
set -e
if [ "$exit_code" -ne 139 ]; then
  echo "FAIL: The executable for $example exited with code $exit_code instead of 139, which SIGSEGV gives." >&2
  exit 1
fi

first_line="ping and pong call each other until the stack runs out"
minimum_calls=1000
if ! awk -v first_line="$first_line" -v minimum_calls="$minimum_calls" '
  NR == 1 { if ($0 != first_line) { print "line 1 is \"" $0 "\""; bad = 1; exit } next }
  {
    expected = (NR % 2 == 0) ? "ping" : "pong"
    if ($0 != expected) { print "line " NR " is \"" $0 "\" instead of \"" expected "\""; bad = 1; exit }
  }
  END {
    if (!bad && NR - 1 < minimum_calls) { print "only " NR - 1 " lines of ping and pong"; bad = 1 }
    exit bad
  }' "$output_file" > "$smoke_test_work_directory/reason.txt"; then
  echo "FAIL: The executable for $example printed the wrong output: $(cat "$smoke_test_work_directory/reason.txt")." >&2
  exit 1
fi

smoke_test_check_dev_full "$example"

echo "PASS: $example compiled, printed ping and pong $(($(wc -l < "$output_file") - 1)) times and ended with SIGSEGV."
