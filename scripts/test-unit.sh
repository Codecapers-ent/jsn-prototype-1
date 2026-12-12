#!/usr/bin/env bash
#
# Builds the compiler and its unit tests, runs every unit test, saves the test runner's output to
# a log and writes the overview of the results with scripts/write-test-overview.sh, one category
# per test file. Exits with code 1, after printing the log, when any test fails or the test binary
# fails without saying which test.
#

set -euo pipefail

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
# The test binary runs from the repository root, because the unit tests make their temporary
# directories under .zig-cache in the working directory. It prints one line per test to standard
# error, such as "<index>/<count> lib.parser.test.test.<test name>...OK".
#
cd "$repository_root"
set +e
zig-out/bin/jsn-tests > "$log_file" 2>&1
exit_code=$?
set -e

#
# "lib.parser.test.test.<name>" is a test in src/lib/parser.test.zig.
#
sed -nE 's#^[0-9]+/[0-9]+ (.+)\.test\.test\.(.+)\.\.\.(OK|SKIP|FAIL.*)$#\3\t\1\t\2#p' "$log_file" \
  | awk -F '\t' 'BEGIN { OFS = "\t" } {
      status = "FAIL"
      if ($1 == "OK" || $1 == "SKIP") { status = "PASS" }
      category = $2
      gsub(/\./, "/", category)
      print status, "src/" category ".test.zig", $3
    }' > "$results_file"
if [ "$exit_code" -ne 0 ] && ! grep -q '^FAIL' "$results_file"; then
  printf 'FAIL\t\tThe test binary exited with code %d (see the log)\n' "$exit_code" \
    >> "$results_file"
fi

"$repository_root/scripts/write-test-overview.sh" "Unit tests" \
  "Every function in src/, each called directly by its own tests." "$results_file"
echo "Log: $log_file"
if [ "$exit_code" -ne 0 ]; then
  cat "$log_file" >&2
  echo "FAIL: The unit tests failed. The test runner's output is above." >&2
  exit 1
fi
echo "PASS: Every unit test passed."
