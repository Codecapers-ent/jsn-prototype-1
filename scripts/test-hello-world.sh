#!/usr/bin/env bash
#
# Smoke test: compiles examples/hello.js with the jsn compiler given as the first argument, runs
# the executable it writes and checks its output and exit code. It also runs the executable with
# standard output on /dev/full and checks it exits with code 1, because a write there fails.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-hello-world.sh <compiler>" >&2
  echo "Compiles examples/hello.js with <compiler>, runs the executable and checks its output." >&2
  exit 2
fi
compiler=$1

repository_root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$repository_root/tmp"
work_directory=$(mktemp -d "$repository_root/tmp/test-hello-world.XXXXXX")
trap 'rm -rf "$work_directory"' EXIT
executable="$work_directory/hello"

"$compiler" "$repository_root/examples/hello.js" "$executable"
if [ ! -x "$executable" ]; then
  echo "FAIL: The compiler wrote no executable file at $executable." >&2
  exit 1
fi

set +e
"$executable" > "$work_directory/output.txt"
exit_code=$?
set -e
if [ "$exit_code" -ne 0 ]; then
  echo "FAIL: The executable exited with code $exit_code instead of 0." >&2
  exit 1
fi
printf 'Hello, world!\n' > "$work_directory/expected.txt"
if ! cmp "$work_directory/expected.txt" "$work_directory/output.txt"; then
  echo "FAIL: The executable printed this instead of 'Hello, world!' and a line feed:" >&2
  cat "$work_directory/output.txt" >&2
  exit 1
fi

set +e
"$executable" > /dev/full
full_exit_code=$?
set -e
if [ "$full_exit_code" -ne 1 ]; then
  echo "FAIL: Writing to /dev/full gave exit code $full_exit_code instead of 1." >&2
  exit 1
fi

echo "PASS: examples/hello.js compiled, printed 'Hello, world!' and exited with code 0."
