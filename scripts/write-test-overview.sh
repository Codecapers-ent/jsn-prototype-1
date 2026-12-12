#!/usr/bin/env bash
#
# Writes the overview of one test suite as Markdown: a heading, a line saying what the suite
# covers, then a collapsible "All tests" line that opens to one line per test, grouped in a
# collapsible line per category when the tests have categories. Any block with a failure in it
# starts open. It prints the overview, and also appends it to $GITHUB_STEP_SUMMARY when that is
# set, so the same overview shows in a local run, in the job log and on the run page.
#
# The results file has one line per test: PASS or FAIL, a tab, the category, a tab and the name
# of the test. An empty category puts the test straight under "All tests".
#

set -euo pipefail

if [ "$#" -ne 3 ]; then
  echo "Usage: scripts/write-test-overview.sh <title> <description> <results-file>" >&2
  echo "Prints the Markdown overview of the test results in <results-file>, and appends it to" >&2
  echo "\$GITHUB_STEP_SUMMARY when that is set." >&2
  exit 2
fi
title=$1
description=$2
results_file=$3

#
# Prints a collapsible summary line for `passed` and `failed` tests, open when any failed.
#
#   $1  the label, such as "All tests" or a category
#   $2  the number of tests that passed
#   $3  the number of tests that failed
#
print_details_start() {
  local label=$1
  local passed=$2
  local failed=$3

  if [ "$failed" -gt 0 ]; then
    echo "<details open>"
    echo "<summary>❌ $label ($failed failed, $passed passed)</summary>"
  else
    echo "<details>"
    echo "<summary>✅ $label ($passed passed)</summary>"
  fi
  echo
}

#
# Prints one line per test in the results whose category is `$1`, marked passed or failed.
#
print_tests() {
  local category=$1

  awk -F '\t' -v category="$category" '$2 == category {
    if ($1 == "PASS") { print "- ✅ " $3 } else { print "- ❌ " $3 }
  }' "$results_file"
  echo
}

#
# Prints how many results with category `$1` have the status `$2`, for every category when `$1`
# is "*".
#
count_results() {
  local category=$1
  local status=$2

  awk -F '\t' -v category="$category" -v status="$status" \
    '$1 == status && (category == "*" || $2 == category) { count++ } END { print count + 0 }' \
    "$results_file"
}

write_overview() {
  echo "### $title"
  echo
  echo "$description"
  echo
  print_details_start "All tests" "$(count_results '*' PASS)" "$(count_results '*' FAIL)"
  print_tests ""
  local category
  while IFS= read -r category; do
    print_details_start "$category" "$(count_results "$category" PASS)" \
      "$(count_results "$category" FAIL)"
    print_tests "$category"
    echo "</details>"
    echo
  done < <(awk -F '\t' '$2 != "" && !seen[$2]++ { print $2 }' "$results_file")
  echo "</details>"
  echo
}

write_overview
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  write_overview >> "$GITHUB_STEP_SUMMARY"
fi
