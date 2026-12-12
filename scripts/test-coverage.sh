#!/usr/bin/env bash
#
# Builds the compiler and its unit tests, runs the unit tests and one compile of
# examples/hello.js under kcov, merges the two reports and fails unless every line of src/
# outside the test files ran. The compile under kcov covers main, which the unit tests cannot
# call because it ends the process. It writes the overview of the coverage, one line per file,
# with scripts/write-test-overview.sh.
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
results_file="$report_directory/coverage.results"
jq -r '.files[] | [(if .covered_lines == .total_lines then "PASS" else "FAIL" end), "",
  "\(.file | sub(".*/src/"; "src/")): \(.covered_lines) of \(.total_lines) lines ran"] | @tsv' \
  "$coverage_file" | sort -t "$(printf '\t')" -k 3 > "$results_file"
"$repository_root/scripts/write-test-overview.sh" "Coverage" \
  "Every line of src/ outside the test files, run by the unit tests and one compile under kcov." \
  "$results_file"
echo "Report: $report_directory/merged/index.html"
if grep -q '^FAIL' "$results_file"; then
  echo "FAIL: Some files in src/ have lines that never ran." >&2
  exit 1
fi
echo "PASS: Every line of src/ ran. Coverage $(jq -r .percent_covered "$coverage_file")%."
