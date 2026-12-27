#!/usr/bin/env bash
#
# Smoke test: compiles a small program with the jsn compiler given as the first argument and
# checks the generated binary holds no compiler code: it must not contain the compiler's usage
# text or its parser and linker messages, as CLAUDE.md states. That the compiler itself needs no
# file beside it is scripts/test-self-contained-compiler.sh's check.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-generated-binary.sh <compiler>" >&2
  echo "Compiles a small program with <compiler> and checks the generated binary" >&2
  echo "for compiler code." >&2
  exit 2
fi
compiler=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")

repository_root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$repository_root/tmp"
work_directory=$(mktemp -d "$repository_root/tmp/test-generated-binary.XXXXXX")
trap 'rm -rf "$work_directory"' EXIT

#
# Fails when `file` contains the fixed text `marker`, naming both. A marker is a string only
# the compiler's own code holds, so finding it in a generated binary breaks a rule in
# CLAUDE.md.
#
#   $1  the file to search
#   $2  the marker text
#   $3  what the marker is
#
check_absent() {
  local file=$1
  local marker=$2
  local what=$3
  if grep -a -q -F -- "$marker" "$file"; then
    echo "FAIL: $file contains $what: $marker" >&2
    exit 1
  fi
}

printf 'console.log("hello from program");\n' > "$work_directory/hello.js"
"$compiler" "$work_directory/hello.js" "$work_directory/hello"
output=$("$work_directory/hello")
if [ "$output" != "hello from program" ]; then
  echo "FAIL: the generated binary printed: $output" >&2
  exit 1
fi

check_absent "$work_directory/hello" "Usage: jsn [--parallel" "the compiler's usage text"
check_absent "$work_directory/hello" "A class static block cannot use" "a parser message"
check_absent "$work_directory/hello" "The executable would grow past its limit" "a linker message"
echo "PASS: the generated binary runs and holds no compiler code."
