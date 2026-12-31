#!/usr/bin/env bash
#
# Builds the compiler, measure, the runtime and their unit tests, runs every unit test of the
# compiler and of the runtime, which makes it the unit test run where kcov runs, on Linux: a failed
# test fails it, as it fails scripts/test-unit.sh. Then it runs one compile of
# examples/hello.js and one measure of that compile under kcov, merges the four reports and fails
# unless every line of src/ outside the test files ran (in CI, unless at least 90% of them ran). The compile and the measure under kcov
# cover the main of jsn and of measure, which the unit tests cannot call because each ends the
# process. It writes the overview of the coverage, one line per file,
# with scripts/write-test-overview.sh.
#

set -euo pipefail

# Fails when the suite runs past its target time (scripts/test-targets.tsv).
source "$(dirname "$0")/test-target-lib.sh"
run_within_target coverage "$0" "$@"
# Records the target's what-changed baseline as the last step of a full run that passed.
source "$(dirname "$0")/baseline-lib.sh"

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-coverage.sh <report-directory>" >&2
  echo "Measures the line coverage of src/ with kcov and writes the report to <report-directory>." >&2
  exit 2
fi
repository_root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$1"
report_directory=$(cd "$1" && pwd)
#
# kcov keeps a report for each build of a binary it measures, in a folder named after the build,
# and --merge counts every one of them, so the reports of earlier builds would count lines that the
# code no longer has. Each run starts with none, so a local run counts the same lines as CI, which
# starts from an empty folder.
#
rm -rf -- "${report_directory:?}/unit-tests" "${report_directory:?}/runtime-tests" \
  "${report_directory:?}/compiler" "${report_directory:?}/measure" "${report_directory:?}/merged"

# test-everything.sh makes the one build of a run before its targets start and says so in
# JSN_BUILT_BY_TEST_EVERYTHING, so a run builds jsn once; run alone, the script builds it here.
if [ -z "${JSN_BUILT_BY_TEST_EVERYTHING:-}" ]; then
  zig build --build-file "$repository_root/build.zig"
fi

#
# kcov runs from the repository root, because the unit tests make their temporary directories
# under .zig-cache in the working directory.
#
cd "$repository_root"
#
# The unit tests run under kcov as scripts/test-unit.sh runs them, through the same
# scripts/unit-test-lib.sh, side by side, every test's line read into the results and each
# binary's exit code kept, so this run is the unit tests: a failed test, a leak the test allocator
# finds, a crash or any other failure fails it, as it fails the plain run, whatever the coverage.
# kcov ends with the exit code of the program it runs. The runtime's own tests cover src/runtime/,
# which executables run from the runtime image where kcov cannot see it.
#
log_directory=$report_directory
results_file="$report_directory/unit-tests.results"
: > "$report_directory/unit-tests.log"
: > "$results_file"
exit_code=0
source "$repository_root/scripts/unit-test-lib.sh"
start_unit_tests jsn-tests kcov --clean --include-path="$repository_root/src" \
  --exclude-pattern=.test.zig "$report_directory/unit-tests"
start_unit_tests jsn-runtime-tests kcov --clean --include-path="$repository_root/src" \
  --exclude-pattern=.test.zig "$report_directory/runtime-tests"
finish_unit_tests jsn-tests src
finish_unit_tests jsn-runtime-tests src/runtime
bash "$repository_root/scripts/write-test-overview.sh" "Unit tests" \
  "Every function in src/, the compiler and the runtime, each called directly by its own tests, run under kcov." \
  "$results_file"
if [ "$exit_code" -ne 0 ]; then
  cat "$report_directory/unit-tests.log" >&2
  echo "FAIL: The unit tests failed under kcov. The test runner's output is above." >&2
  exit 1
fi
echo "PASS: Every unit test passed."
kcov --clean --include-path="$repository_root/src" --exclude-pattern=.test.zig \
  "$report_directory/compiler" zig-out/bin/jsn examples/hello.js "$report_directory/hello"
kcov --clean --include-path="$repository_root/src" --exclude-pattern=.test.zig \
  "$report_directory/measure" zig-out/bin/measure "$report_directory/measurement.txt" \
  zig-out/bin/jsn examples/hello.js "$report_directory/hello-measured"
kcov --merge "$report_directory/merged" \
  "$report_directory/unit-tests" "$report_directory/runtime-tests" "$report_directory/compiler" \
  "$report_directory/measure"

coverage_file="$report_directory/merged/kcov-merged/coverage.json"
results_file="$report_directory/coverage.results"
jq -r '.files[] | [(if .covered_lines == .total_lines then "PASS" else "FAIL" end), "",
  "\(.file | sub(".*/src/"; "src/")): \(.covered_lines) of \(.total_lines) lines ran"] | @tsv' \
  "$coverage_file" | sort -t "$(printf '\t')" -k 3 > "$results_file"
#
# A local run fails unless every line of every file ran. In CI, where GitHub sets CI to true, the
# check is looser: it passes when the lines that ran make up at least COVERAGE_MINIMUM_PERCENT of
# src/, 90 unless set, since some files, such as the macOS and Windows platform layers, cannot
# run on the Linux runner. COVERAGE_MINIMUM_PERCENT sets the share for a local run too.
#
minimum_percent=${COVERAGE_MINIMUM_PERCENT:-100}
if [ "${CI:-}" = "true" ]; then
  minimum_percent=${COVERAGE_MINIMUM_PERCENT:-90}
fi
percent=$(jq -r .percent_covered "$coverage_file")
covered_lines=$(jq -r .covered_lines "$coverage_file")
total_lines=$(jq -r .total_lines "$coverage_file")
#
# The total goes first, under the heading, so the run summary shows the percentage and the
# minimum before the list of files.
#
coverage_mark="✅"
if ! awk -v percent="$percent" -v minimum="$minimum_percent" 'BEGIN { exit !(percent >= minimum) }'; then
  coverage_mark="❌"
fi
bash "$repository_root/scripts/write-test-overview.sh" "Coverage" \
  "**$coverage_mark Unit test coverage: $percent% of the lines of src/ ran ($covered_lines of $total_lines), and at least $minimum_percent% is required here.**

Every line of src/ outside the test files, the compiler and the runtime, run by the unit tests, one compile and one measure under kcov." \
  "$results_file"
echo "Report: $report_directory/merged/index.html"
#
# The IPv6 test of node:net skips itself on a machine with no IPv6, such as some containers,
# so the run can finish there; the note says so, since the lines only it runs count as not run.
#
if grep -q 'BoundSocket ipv6 and connect validation edges\.\.\.SKIP' "$report_directory/unit-tests.log"; then
  echo "Note: this machine has no IPv6, so the node:net test \"BoundSocket ipv6 and connect validation edges\" was skipped."
fi

if ! grep -q '^FAIL' "$results_file"; then
  echo "PASS: Every line of src/ ran. Coverage $percent%."
  record_baseline unit-tests
  record_baseline coverage
  exit 0
fi
if awk -v percent="$percent" -v minimum="$minimum_percent" 'BEGIN { exit !(minimum < 100 && percent >= minimum) }'; then
  echo "PASS: Coverage $percent%, at least the $minimum_percent% required here, though some files in src/ have lines that never ran."
  # test-everything.sh holds coverage to the 90% CI requires, so a lower minimum records nothing.
  baseline_partial=""
  if awk -v minimum="$minimum_percent" 'BEGIN { exit !(minimum < 90) }'; then
    baseline_partial="its minimum of $minimum_percent% is below the 90% CI requires"
  fi
  record_baseline unit-tests
  record_baseline coverage "" "$baseline_partial"
  exit 0
fi
echo "FAIL: Some files in src/ have lines that never ran. Coverage $percent%, and $minimum_percent% is required here." >&2
exit 1
