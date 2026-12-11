#!/usr/bin/env bash
#
# Builds the compiler and its unit tests, runs the unit tests and one compile of
# examples/hello.js under kcov, merges the two reports and fails unless every line of src/
# outside the test files ran. The compile under kcov covers main, which the unit tests cannot
# call because it ends the process.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-coverage.sh <report-directory>" >&2
  echo "Measures the line coverage of src/ with kcov and writes the report to <report-directory>." >&2
  exit 2
fi
repository_root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$1"
report_directory=$(cd "$1" && pwd)

zig build --build-file "$repository_root/build.zig"

#
# kcov runs from the repository root, because the unit tests make their temporary directories
# under .zig-cache in the working directory.
#
cd "$repository_root"
kcov --clean --include-path="$repository_root/src" --exclude-pattern=.test.zig \
  "$report_directory/unit-tests" zig-out/bin/jsn-tests
kcov --clean --include-path="$repository_root/src" --exclude-pattern=.test.zig \
  "$report_directory/compiler" zig-out/bin/jsn examples/hello.js "$report_directory/hello"
kcov --merge "$report_directory/merged" \
  "$report_directory/unit-tests" "$report_directory/compiler"

coverage_file="$report_directory/merged/kcov-merged/coverage.json"
uncovered=$(jq -r '.files[] | select(.covered_lines != .total_lines)
  | "\(.file): \(.covered_lines) of \(.total_lines) lines ran"' "$coverage_file")
if [ -n "$uncovered" ]; then
  echo "FAIL: These files have lines that never ran:" >&2
  echo "$uncovered" >&2
  echo "Report: $report_directory/merged/index.html" >&2
  exit 1
fi
echo "PASS: Every line of src/ ran. Coverage $(jq -r .percent_covered "$coverage_file")%."
echo "Report: $report_directory/merged/index.html"
