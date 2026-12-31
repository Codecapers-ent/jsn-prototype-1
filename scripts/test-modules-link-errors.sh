#!/usr/bin/env bash
#
# Smoke test of link errors: checks each entry module in examples/modules/link-errors against node,
# live. Each entry imports a name that does not resolve: a name the module does not export, a name
# that two `export *` declarations make ambiguous, or a name re-exported in a circle, or imports a
# module with import attributes node refuses. node v26 finds the error when it loads and links the
# modules, so it must exit with a code other than 0, print nothing on standard output (no module
# runs) and print a SyntaxError or an ERR_IMPORT_ATTRIBUTE error on standard error. jsn finds the error
# when it compiles the program, so the jsn compiler given as the first argument must exit with a
# code other than 0 and write no executable. The modules in lib/ are not entries, since each one
# alone either links or fails for the same reason as the entry that imports it.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-modules-link-errors.sh <compiler>" >&2
  echo "Checks that node refuses each entry module in examples/modules/link-errors before it" >&2
  echo "runs, and that <compiler> refuses to compile it." >&2
  exit 2
fi
compiler=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
source "$(dirname "$0")/smoke-test-lib.sh"
smoke_test_require_node || exit 1
cd "$(dirname "$0")/.."
smoke_test_make_work_directory

folder=examples/modules/link-errors
examples=()
while IFS= read -r example; do
  examples+=("$example")
done < <(find "$folder" -maxdepth 1 -name '*.js' | LC_ALL=C sort)
if [ "${#examples[@]}" -eq 0 ]; then
  echo "FAIL: No entry module (.js file) was found in $folder." >&2
  exit 1
fi

failure_count=0
for example in "${examples[@]}"; do
  name=$(basename "$example" .js)
  work_directory="$smoke_test_work_directory/$name"
  mkdir -p "$work_directory"
  failed=0

  node_exit_code=0
  (cd "$folder" && smoke_test_run_with_time_limit \
    node "$name.js" < /dev/null \
    > "$work_directory/node.stdout" 2> "$work_directory/node.stderr") || node_exit_code=$?
  if [ "$node_exit_code" -eq 0 ]; then
    echo "FAIL: $example: node ran it with exit code 0, so it is not refused." >&2
    failed=1
  fi
  if [ -s "$work_directory/node.stdout" ]; then
    echo "FAIL: $example: a module ran under node, so linking did not fail first. node printed:" >&2
    head -n 20 "$work_directory/node.stdout" | sed 's/^/  /' >&2
    failed=1
  fi
  if ! grep -qE 'SyntaxError|TypeError \[ERR_(IMPORT_ATTRIBUTE_|UNKNOWN_FILE_EXTENSION)' "$work_directory/node.stderr"; then
    echo "FAIL: $example: node did not report a SyntaxError, an import attribute error or an unknown file extension. Its standard error:" >&2
    head -n 20 "$work_directory/node.stderr" | sed 's/^/  /' >&2
    failed=1
  fi

  executable="$work_directory/program"
  compile_exit_code=0
  smoke_test_run_with_time_limit "$compiler" "$example" "$executable" \
    > "$work_directory/compile.txt" 2>&1 || compile_exit_code=$?
  if [ "$compile_exit_code" -eq 0 ]; then
    echo "FAIL: $example: jsn compiled it (exit code 0), but it must refuse it." >&2
    failed=1
  elif [ -e "$executable" ]; then
    echo "FAIL: $example: jsn exited with code $compile_exit_code but wrote an executable." >&2
    failed=1
  fi

  if [ "$failed" -ne 0 ]; then
    failure_count=$((failure_count + 1))
    continue
  fi
  echo "PASS: $example: node refused it before it ran (exit code $node_exit_code)" \
    "and jsn refused to compile it: $(head -n 1 "$work_directory/compile.txt")"
done

if [ "$failure_count" -ne 0 ]; then
  echo "FAIL: $failure_count of the ${#examples[@]} entry modules in $folder did not fail to" \
    "link as they must." >&2
  exit 1
fi
echo "PASS: All ${#examples[@]} entry modules in $folder were refused by node and by jsn."
