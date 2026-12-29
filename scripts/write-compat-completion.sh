#!/usr/bin/env bash
#
# Writes the project's completion as Markdown, worked out from the compatibility checklists that
# check-compat-esm.sh, check-compat-stdlib.sh, check-compat-node.sh, check-compat-bun.sh,
# check-conformance.sh (the JavaScript conformance checklist) and check-compat-typescript.sh wrote:
# a heading, a line with how many of all their counted checks jsn passes and its percentage,
# then a table with each checklist's own count and percentage. It counts the results files the
# checklists were written from, with the same rule: a check node v26 fails itself is listed but not
# counted. It prints the completion, and also appends it to $GITHUB_STEP_SUMMARY when that is set,
# so it shows on the run page after the checklists. The checklists say how jsn behaves on the
# platform they ran on, which may differ from another's, so the heading and the line name this
# machine's platform, such as x86_64-linux; the script runs where the checklists ran.
#
# A result directory with no checklist, such as when its check could not run, is named and left out
# of the count. The script ends with code 1 only when none of them has a checklist.
#

set -euo pipefail

if [ "$#" -eq 0 ]; then
  echo "Usage: scripts/write-compat-completion.sh <result-directory>..." >&2
  echo "Prints the completion worked out from the checklists in each <result-directory>, and" >&2
  echo "appends it to \$GITHUB_STEP_SUMMARY when that is set." >&2
  exit 2
fi

#
# Prints a percentage with one decimal, or 0.0 when there is nothing to count.
#
#   $1  the number of checks passed
#   $2  the number of checks counted
#
percent() {
  awk -v passed="$1" -v counted="$2" \
    'BEGIN { printf "%.1f", (counted > 0) ? passed * 100 / counted : 0 }'
}

all_passed=0
all_counted=0
rows=""
removed=""
missing=""
for result_directory in "$@"; do
  results_file="$result_directory/results.tsv"
  checklist_file="$results_file.md"
  if [ ! -s "$results_file" ] || [ ! -s "$checklist_file" ]; then
    missing="$missing $result_directory"
    continue
  fi
  title=$(sed -n 's/^### //p' "$checklist_file" | head -n 1)
  counted=$(awk -F '\t' '$4 != "FAIL"' "$results_file" | wc -l | tr -d ' ')
  passed=$(awk -F '\t' '$3 == "PASS" && $4 != "FAIL"' "$results_file" | wc -l | tr -d ' ')
  all_passed=$((all_passed + passed))
  all_counted=$((all_counted + counted))
  rows="$rows| $title | $passed of $counted | $(percent "$passed" "$counted")% |"$'\n'
  #
  # removed.tsv, when a check writes one, names each feature whose checks were taken out of the
  # checklist and how many: the feature, then the number of checks, separated by a tab.
  #
  if [ -s "$result_directory/removed.tsv" ]; then
    while IFS=$'\t' read -r feature removed_count; do
      removed="$removed| $title | $feature | $removed_count |"$'\n'
    done < "$result_directory/removed.tsv"
  fi
done

if [ -z "$rows" ]; then
  echo "FAIL: None of the result directories has a checklist:$missing" >&2
  exit 1
fi

#
# The platform of this machine, in jsn's target names, for the heading and the line.
#
case "$(uname -m)" in
  x86_64 | amd64) processor=x86_64 ;;
  arm64 | aarch64) processor=aarch64 ;;
  *) processor=$(uname -m) ;;
esac
case "$(uname -s)" in
  Linux) system=linux ;;
  Darwin) system=macos ;;
  MINGW* | MSYS* | CYGWIN*) system=windows ;;
  *) system=$(uname -s) ;;
esac
platform="$processor-$system"

completion_file=$(mktemp)
trap 'rm -f "$completion_file"' EXIT
{
  echo "### Project completion on $platform"
  echo
  echo "On $platform, jsn passes **$all_passed of $all_counted** checks across the compatibility" \
    "checklists, so the project is **$(percent "$all_passed" "$all_counted")%** complete there."
  echo
  echo "| Checklist | Checks passed | Completion |"
  echo "| --- | --- | --- |"
  printf '%s' "$rows"
  if [ -n "$removed" ]; then
    echo
    echo "#### Features removed from the checklists"
    echo
    echo "These features are banned in jsn, so their checks are taken out and not counted."
    echo
    echo "| Checklist | Feature | Checks removed |"
    echo "| --- | --- | --- |"
    printf '%s' "$removed"
  fi
  if [ -n "$missing" ]; then
    echo
    echo "Left out, since their check wrote no checklist:$missing"
  fi
  echo
} > "$completion_file"

cat "$completion_file"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  cat "$completion_file" >> "$GITHUB_STEP_SUMMARY"
fi
