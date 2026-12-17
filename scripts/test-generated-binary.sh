#!/usr/bin/env bash
#
# Smoke test: compiles a small program with the jsn compiler given as the first argument and
# checks the generated binary holds no compiler code and the compiler holds no runtime: the
# generated binary must not contain the compiler's usage text or its parser and linker
# messages, and the compiler must not contain a runtime-only message, since the runtime is
# its own library file linked into the generated binary. CLAUDE.md states both rules. It also
# copies the compiler alone into a bin folder with no lib folder beside it and checks the
# compile stops with an error naming the runtime library file it looked for, then copies the
# library files beside it and checks the copied compiler compiles and the program runs, from
# a working directory away from both.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-generated-binary.sh <compiler>" >&2
  echo "Compiles a small program with <compiler> and checks the generated binary" >&2
  echo "for compiler code and the compiler for the runtime." >&2
  exit 2
fi
compiler=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")

repository_root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$repository_root/tmp"
work_directory=$(mktemp -d "$repository_root/tmp/test-generated-binary.XXXXXX")
trap 'rm -rf "$work_directory"' EXIT

#
# Fails when `file` contains the fixed text `marker`, naming both. A marker is a string only
# the compiler or only the runtime holds, so finding it in the other binary breaks a rule in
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
check_absent "$compiler" "Fatal: the runtime ran out of memory." "a runtime-only message"

#
# The runtime library file for this machine's processor, which a compile for the default
# target reads from the lib folder beside the compiler's bin folder.
#
case "$(uname -m)" in
  x86_64 | amd64) runtime_library="jsn-runtime-x86_64" ;;
  aarch64 | arm64) runtime_library="jsn-runtime-aarch64" ;;
  *)
    echo "FAIL: uname -m gives $(uname -m), which names no runtime library file." >&2
    exit 1
    ;;
esac
compiler_directory=$(dirname "$compiler")
installed_library="$compiler_directory/../lib/$runtime_library"
if [ ! -f "$installed_library" ]; then
  echo "FAIL: There is no runtime library at $installed_library, beside the compiler." >&2
  exit 1
fi

#
# A compiler copied without its library files must refuse to compile and name the file it
# looked for, because it holds no runtime of its own.
#
mkdir -p "$work_directory/copied/bin" "$work_directory/elsewhere"
copied_compiler="$work_directory/copied/bin/$(basename "$compiler")"
cp "$compiler" "$copied_compiler"
set +e
missing_output=$(cd "$work_directory/elsewhere" && "$copied_compiler" \
  "$work_directory/hello.js" "$work_directory/copied-hello" 2>&1)
missing_exit_code=$?
set -e
if [ "$missing_exit_code" -ne 1 ]; then
  echo "FAIL: the copied compiler without its runtime library exited with code" \
    "$missing_exit_code: $missing_output" >&2
  exit 1
fi
case "$missing_output" in
  *"Cannot read the runtime library"*"lib/$runtime_library"*) ;;
  *"Cannot read the runtime library"*"lib\\$runtime_library"*) ;;
  *)
    echo "FAIL: the copied compiler without its runtime library printed: $missing_output" >&2
    exit 1
    ;;
esac
if [ -e "$work_directory/copied-hello" ]; then
  echo "FAIL: the copied compiler without its runtime library wrote an executable." >&2
  exit 1
fi

#
# With the library files copied into the lib folder beside the copied compiler, the same
# compile works from a working directory away from both, and the program runs.
#
mkdir -p "$work_directory/copied/lib"
cp "$compiler_directory/../lib/jsn-runtime-x86_64" "$work_directory/copied/lib/"
cp "$compiler_directory/../lib/jsn-runtime-aarch64" "$work_directory/copied/lib/"
(cd "$work_directory/elsewhere" && "$copied_compiler" \
  "$work_directory/hello.js" "$work_directory/copied-hello")
copied_output=$("$work_directory/copied-hello")
if [ "$copied_output" != "hello from program" ]; then
  echo "FAIL: the program the copied compiler wrote printed: $copied_output" >&2
  exit 1
fi

echo "PASS: the generated binary holds no compiler code, the compiler holds no runtime, and" \
  "the compiler reads its runtime library from beside itself."
