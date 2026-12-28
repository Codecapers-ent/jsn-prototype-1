#!/usr/bin/env bash
#
# Builds the compiler, the runtime and their unit tests, runs every unit test, saves the test runner's output to
# a log and writes the overview of the results with scripts/write-test-overview.sh, one category
# per test file. Exits with code 1, after printing the log, when any test fails or the test binary
# fails without saying which test.
#

set -euo pipefail

# Fails when the suite runs past its target time (scripts/test-targets.tsv).
source "$(dirname "$0")/test-target-lib.sh"
run_within_target unit-tests "$0" "$@"
# Records the target's what-changed baseline as the last step of a full run that passed.
source "$(dirname "$0")/baseline-lib.sh"

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-unit.sh <log-directory>" >&2
  echo "Runs every unit test and writes the log and the results to <log-directory>." >&2
  exit 2
fi
repository_root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$1"
log_directory=$(cd "$1" && pwd)
log_file="$log_directory/unit-tests.log"
results_file="$log_directory/unit-tests.results"

zig build --build-file "$repository_root/build.zig"

#
# Each test binary runs from the repository root, because the unit tests make their temporary
# directories under .zig-cache in the working directory. It prints one line per test to standard
# error, such as "<index>/<count> lib.parser.test.test.<test name>...OK". jsn-tests holds the
# compiler's tests (src/main.zig and what it imports) and jsn-runtime-tests the runtime's
# (src/runtime/runtime.zig and what it imports), so a runtime test file's category is under
# src/runtime/.
#
# The two binaries run side by side, each on a processor of its own, since each test runner runs
# its tests one at a time: start_tests starts one, and finish_tests waits for it and adds its log
# and results, the compiler's first, so the files read the same as when they ran in turn.
#
# Usage: start_tests <binary>; finish_tests <binary> <source folder of its root file>
#
cd "$repository_root"
: > "$log_file"
: > "$results_file"
exit_code=0
start_tests() {
  local binary=$1 binary_log="$log_directory/$1.log"
  #
  # The output goes to the console as each test runs, as well as to the log, so a test that
  # never ends shows in a CI job's log as the last name printed.
  #
  (
    set +e
    "zig-out/bin/$binary" 2>&1 | tee "$binary_log"
    echo "${PIPESTATUS[0]}" > "$binary_log.exit"
  ) &
  # macOS's bash 3.2 has no associative arrays, so the process id is kept in a file.
  echo "$!" > "$binary_log.pid"
}
finish_tests() {
  local binary=$1 folder=$2 binary_log="$log_directory/$1.log" binary_exit_code
  wait "$(cat "$binary_log.pid")" || true
  rm -f "$binary_log.pid"
  binary_exit_code=$(cat "$binary_log.exit" 2> /dev/null || echo 1)
  rm -f "$binary_log.exit"
  cat "$binary_log" >> "$log_file"
  #
  # "lib.parser.test.test.<name>" is a test in src/lib/parser.test.zig.
  #
  sed -nE 's#^[0-9]+/[0-9]+ (.+)\.test\.test\.(.+)\.\.\.(OK|SKIP|FAIL.*)$#\3\t\1\t\2#p' "$binary_log" \
    | awk -F '\t' -v folder="$folder" 'BEGIN { OFS = "\t" } {
        status = "FAIL"
        if ($1 == "OK" || $1 == "SKIP") { status = "PASS" }
        category = $2
        gsub(/\./, "/", category)
        print status, folder "/" category ".test.zig", $3
      }' >> "$results_file"
  if [ "$binary_exit_code" -ne 0 ]; then
    exit_code=$binary_exit_code
    if ! grep -q "^FAIL" "$results_file"; then
      printf 'FAIL\t\t%s exited with code %d (see the log)\n' "$binary" "$binary_exit_code" \
        >> "$results_file"
    fi
  fi
}
start_tests jsn-tests
start_tests jsn-runtime-tests
finish_tests jsn-tests src
finish_tests jsn-runtime-tests src/runtime

bash "$repository_root/scripts/write-test-overview.sh" "Unit tests" \
  "Every function in src/, the compiler and the runtime, each called directly by its own tests." "$results_file"
echo "Log: $log_file"
#
# The IPv6 test of node:net skips itself on a machine with no IPv6, such as some containers.
#
if grep -q 'BoundSocket ipv6 and connect validation edges\.\.\.SKIP' "$log_file"; then
  echo "Note: this machine has no IPv6, so the node:net test \"BoundSocket ipv6 and connect validation edges\" was skipped."
fi
if [ "$exit_code" -ne 0 ]; then
  cat "$log_file" >&2
  echo "FAIL: The unit tests failed. The test runner's output is above." >&2
  exit 1
fi
echo "PASS: Every unit test passed."
record_baseline unit-tests
