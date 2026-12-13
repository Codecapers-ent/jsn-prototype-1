#!/usr/bin/env bash
#
# Smoke test of the parser, checked against node live: for every examples/syntax/*.js file it runs
# scripts/acorn-tree.mjs under node, which prints acorn's syntax tree of the file in the format of
# `jsn --parse`, runs `<compiler> --parse` on the same file, and checks that both exit with code 0
# and print the same tree, byte for byte. No stored tree is read. Acorn comes from the directory in
# ACORN_DIRECTORY, by default tmp/node-tools in the repository, where scripts/install-acorn.sh puts
# it. It runs from the repository root with relative paths and compares bytes with cmp, so it runs
# the same under Git Bash on Windows.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-syntax.sh <compiler>" >&2
  echo "Parses every examples/syntax/*.js file with acorn under node and with" >&2
  echo "'<compiler> --parse' and checks that the two trees are the same." >&2
  echo "Acorn comes from \$ACORN_DIRECTORY (default tmp/node-tools); scripts/install-acorn.sh" >&2
  echo "installs it there." >&2
  exit 2
fi
compiler=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
if [ -n "${ACORN_DIRECTORY:-}" ]; then
  acorn_directory=$(cd "$ACORN_DIRECTORY" 2> /dev/null && pwd || echo "$ACORN_DIRECTORY")
fi
cd "$(dirname "$0")/.."
source scripts/smoke-test-lib.sh
smoke_test_require_node || exit 1
acorn_directory=${acorn_directory:-$(pwd)/tmp/node-tools}
if [ ! -f "$acorn_directory/node_modules/acorn/dist/acorn.mjs" ]; then
  echo "FAIL: The syntax trees are compared with acorn's, and acorn is not installed in" \
    "$acorn_directory. Run scripts/install-acorn.sh to install it there, or set ACORN_DIRECTORY" \
    "to a directory whose node_modules holds acorn, and run this again." >&2
  exit 1
fi
mkdir -p tmp
work_directory=$(mktemp -d tmp/test-syntax.XXXXXX)
trap 'rm -rf "$work_directory"' EXIT

failed_count=0
passed_count=0
for source in examples/syntax/*.js; do
  name=$(basename "$source" .js)
  acorn_tree="$work_directory/$name.acorn.tree"
  acorn_errors="$work_directory/$name.acorn.errors"
  jsn_tree="$work_directory/$name.jsn.tree"
  jsn_errors="$work_directory/$name.jsn.errors"
  set +e
  node scripts/acorn-tree.mjs "$source" "$acorn_directory" > "$acorn_tree" 2> "$acorn_errors"
  acorn_exit_code=$?
  "$compiler" --parse "$source" > "$jsn_tree" 2> "$jsn_errors"
  jsn_exit_code=$?
  set -e
  if [ "$acorn_exit_code" -ne 0 ]; then
    echo "FAIL: acorn (node) could not parse $source and exited with code $acorn_exit_code." \
      "Its errors:" >&2
    cat "$acorn_errors" >&2
    failed_count=$((failed_count + 1))
    continue
  fi
  if [ "$jsn_exit_code" -ne 0 ]; then
    echo "FAIL: '--parse $source' exited with code $jsn_exit_code instead of 0. Its errors:" >&2
    cat "$jsn_errors" >&2
    failed_count=$((failed_count + 1))
    continue
  fi
  if ! cmp -s "$acorn_tree" "$jsn_tree"; then
    echo "FAIL: '--parse $source' printed a tree other than acorn's. The differences:" >&2
    diff -u -L "acorn (node)" -L "jsn" "$acorn_tree" "$jsn_tree" >&2 || true
    failed_count=$((failed_count + 1))
    continue
  fi
  passed_count=$((passed_count + 1))
done

if [ "$failed_count" -ne 0 ]; then
  echo "FAIL: $failed_count of the $((failed_count + passed_count)) examples in examples/syntax" \
    "gave a tree other than acorn's, or failed." >&2
  exit 1
fi
echo "PASS: Every one of the $passed_count examples in examples/syntax gave acorn's tree."
