#!/usr/bin/env bash
#
# Smoke test of link errors: checks each entry module in examples/modules/link-errors against node,
# live. Each entry imports a name that does not resolve: a name the module does not export, a name
# that two `export *` declarations make ambiguous, or a name re-exported in a circle. node v22 finds
# the error when it links the modules, so it must exit with a code other than 0, print nothing on
# standard output (no module runs) and print a SyntaxError on standard error. jsn finds the error
# when it compiles the program, so the jsn compiler given as the first argument must exit with a
# code other than 0 and write no executable. The modules in lib/ are not entries, since each one
# alone either links or fails for the same reason as the entry that imports it.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-modules-link-errors.sh <compiler>" >&2
  echo "Checks that node fails to link each entry module in examples/modules/link-errors with a" >&2
  echo "SyntaxError, and that <compiler> refuses to compile it." >&2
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
    node --experimental-default-type=module "$name.js" < /dev/null \
    > "$work_directory/node.stdout" 2> "$work_directory/node.stderr") || node_exit_code=$?
  if [ "$node_exit_code" -eq 0 ]; then
    echo "FAIL: $example: node ran it with exit code 0, so it is not a link error." >&2
    failed=1
  fi
  if [ -s "$work_directory/node.stdout" ]; then
    echo "FAIL: $example: a module ran under node, so linking did not fail first. node printed:" >&2
    head -n 20 "$work_directory/node.stdout" | sed 's/^/  /' >&2
    failed=1
  fi
  if ! grep -q 'SyntaxError' "$work_directory/node.stderr"; then
    echo "FAIL: $example: node did not report a SyntaxError. Its standard error:" >&2
    head -n 20 "$work_directory/node.stderr" | sed 's/^/  /' >&2
    failed=1
  fi

  executable="$work_directory/program"
  compile_exit_code=0
  smoke_test_run_with_time_limit "$compiler" "$example" "$executable" \
    > "$work_directory/compile.txt" 2>&1 || compile_exit_code=$?
  if [ "$compile_exit_code" -eq 0 ]; then
    echo "FAIL: $example: jsn compiled it (exit code 0), but linking it must fail." >&2
    failed=1
  elif [ -e "$executable" ]; then
    echo "FAIL: $example: jsn exited with code $compile_exit_code but wrote an executable." >&2
    failed=1
  fi

  if [ "$failed" -ne 0 ]; then
    failure_count=$((failure_count + 1))
    continue
  fi
  echo "PASS: $example: node failed to link it with a SyntaxError (exit code $node_exit_code)" \
    "and jsn refused to compile it: $(head -n 1 "$work_directory/compile.txt")"
done

if [ "$failure_count" -ne 0 ]; then
  echo "FAIL: $failure_count of the ${#examples[@]} entry modules in $folder did not fail to" \
    "link as they must." >&2
  exit 1
fi
echo "PASS: All ${#examples[@]} entry modules in $folder failed to link under node and jsn."
