#!/usr/bin/env bash
#
# Writes the project's overall completion as a percentage, derived from the results of the
# compatibility checks: the checks jsn passes over all the checks every checklist counts, so a
# check that node fails too is left out, as in each checklist. It prints the line, appends it to
# $GITHUB_STEP_SUMMARY when that is set, and skips a results file that does not exist.
#

set -euo pipefail

if [ "$#" -eq 0 ]; then
  echo "Usage: scripts/write-compat-total.sh <results.tsv>..." >&2
  exit 2
fi

files=()
for file in "$@"; do
  [ -f "$file" ] && files+=("$file")
done
if [ "${#files[@]}" -eq 0 ]; then
  echo "No results to total."
  exit 0
fi

line=$(awk -F '\t' '$4 != "FAIL" { total++; if ($3 == "PASS") passed++ }
  END {
    printf "### Project completion\n\njsn passes **%d of %d** checks across %d checklists:" \
      " **%.1f%%** complete.\n", passed, total, ARGC - 1, total ? 100 * passed / total : 0
  }' "${files[@]}")
echo "$line"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  printf '%s\n' "$line" >> "$GITHUB_STEP_SUMMARY"
fi
