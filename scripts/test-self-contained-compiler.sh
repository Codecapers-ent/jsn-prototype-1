#!/usr/bin/env bash
#
# Smoke test: jsn is one self-contained file. It copies the jsn compiler given as the first
# argument, or with no argument the jsn on the PATH, followed through any symbolic links to the
# file itself, alone into folders with nothing else beside it, and checks that each copy compiles
# a TypeScript hello world whose executable prints "Hello, world!" and nothing else and exits
# with code 0, and writes an executable for every target, both processors included, from a
# working directory away from the copy. It needs nothing but the compiler, not node. The
# folders are an empty folder, a bin folder with an empty lib folder beside it, as a compiler
# installed in ~/.local/bin has, and a folder holding only a symbolic link to the copy.
# CLAUDE.md's rule "jsn is one self-contained file" states the behaviour this test checks.
#

set -euo pipefail

if [ "$#" -gt 1 ]; then
  echo "Usage: scripts/test-self-contained-compiler.sh [<compiler>]" >&2
  echo "Copies <compiler>, or the jsn on the PATH, alone into folders with nothing beside it" >&2
  echo "and checks each copy compiles hello.ts into an executable that prints Hello, world!" >&2
  echo "and writes an executable for every target." >&2
  exit 2
fi
if [ "$#" -eq 1 ]; then
  compiler=$1
else
  if ! compiler=$(command -v jsn); then
    echo "FAIL: No compiler was given and there is no jsn on the PATH. Put jsn on the PATH or" \
      "give its path: scripts/test-self-contained-compiler.sh <compiler>" >&2
    exit 1
  fi
fi

#
# Follows `compiler` through every symbolic link to the file itself, so the test copies the
# compiler and not a link to it.
#
while [ -L "$compiler" ]; do
  link=$(readlink "$compiler")
  case "$link" in
    /*) compiler=$link ;;
    *) compiler=$(dirname "$compiler")/$link ;;
  esac
done
if [ ! -f "$compiler" ]; then
  echo "FAIL: There is no compiler at $compiler." >&2
  exit 1
fi
compiler=$(cd "$(dirname "$compiler")" && pwd)/$(basename "$compiler")
echo "Testing the compiler $compiler."

repository_root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$repository_root/tmp"
work_directory=$(mktemp -d "$repository_root/tmp/test-self-contained-compiler.XXXXXX")
trap 'rm -rf "$work_directory"' EXIT

#
# The program: a TypeScript hello world.
#
mkdir -p "$work_directory/program" "$work_directory/elsewhere"
printf 'const greeting: string = "Hello, world!";\nconsole.log(greeting);\n' \
  > "$work_directory/program/hello.ts"

#
# Prints `count` bytes of `file` from byte `offset` as lowercase hex with no spaces, so a check
# can compare them with the bytes an executable's header must hold.
#
#   $1  the file
#   $2  the offset of the first byte
#   $3  the number of bytes
#
read_hex() {
  od -A n -t x1 -j "$2" -N "$3" "$1" | tr -d ' \n'
}

#
# Prints the bytes that identify an executable for `target`: the ELF magic number and machine,
# the Mach-O magic number and CPU type, or the PE file's DOS magic number.
#
#   $1  the executable
#   $2  the target
#
header_of() {
  local executable=$1
  case "$2" in
    *-linux) echo "$(read_hex "$executable" 0 4)-$(read_hex "$executable" 18 2)" ;;
    *-macos) echo "$(read_hex "$executable" 0 4)-$(read_hex "$executable" 4 4)" ;;
    *-windows) read_hex "$executable" 0 2 ;;
  esac
}

#
# The header bytes header_of gives for an executable of each target.
#
expected_header() {
  case "$1" in
    x86_64-linux) echo 7f454c46-3e00 ;;
    aarch64-linux) echo 7f454c46-b700 ;;
    x86_64-macos) echo cffaedfe-07000001 ;;
    aarch64-macos) echo cffaedfe-0c000001 ;;
    x86_64-windows) echo 4d5a ;;
  esac
}

failures=0

#
# Checks one copy of the compiler: hello.ts compiled by it gives an executable that prints
# "Hello, world!" and a line feed on standard output, nothing on standard error, and exits with
# code 0, and it writes an executable for every target, each compile run from a working
# directory away from the copy.
#
#   $1  the copy of the compiler, or a link to it
#   $2  what the copy is, for the messages
#
check_copy() {
  local copy=$1
  local what=$2
  local name
  name=$(basename "$(dirname "$copy")")

  local program="$work_directory/hello-$name"
  local output
  if ! output=$(cd "$work_directory/elsewhere" && "$copy" "$work_directory/program/hello.ts" \
    "$program" 2>&1); then
    echo "FAIL: jsn $what could not compile hello.ts. It printed: $output" >&2
    failures=$((failures + 1))
  else
    local exit_code=0
    (cd "$work_directory/elsewhere" && "$program" > "$program.stdout" 2> "$program.stderr") \
      || exit_code=$?
    if [ "$exit_code" -ne 0 ]; then
      echo "FAIL: the hello.ts jsn $what compiled exited with code $exit_code." >&2
      failures=$((failures + 1))
    elif ! printf 'Hello, world!\n' | cmp -s - "$program.stdout"; then
      echo "FAIL: the hello.ts jsn $what compiled printed: $(cat "$program.stdout")" >&2
      failures=$((failures + 1))
    elif [ -s "$program.stderr" ]; then
      echo "FAIL: the hello.ts jsn $what compiled wrote to standard error:" \
        "$(cat "$program.stderr")" >&2
      failures=$((failures + 1))
    else
      echo "PASS: jsn $what compiled hello.ts, and the executable printed Hello, world!"
    fi
  fi

  local target
  local executable
  for target in x86_64-linux aarch64-linux x86_64-macos aarch64-macos x86_64-windows; do
    executable="$work_directory/hello-$name-$target"
    if ! output=$(cd "$work_directory/elsewhere" && "$copy" --target "$target" \
      "$work_directory/program/hello.ts" "$executable" 2>&1); then
      echo "FAIL: jsn $what could not compile hello.ts for $target. It printed: $output" >&2
      failures=$((failures + 1))
      continue
    fi
    if [ "$(header_of "$executable" "$target")" != "$(expected_header "$target")" ]; then
      echo "FAIL: jsn $what wrote an executable for $target whose header is" \
        "$(header_of "$executable" "$target") instead of $(expected_header "$target")." >&2
      failures=$((failures + 1))
      continue
    fi
    echo "PASS: jsn $what wrote an executable for $target."
  done
}

#
# jsn copied alone into an empty folder.
#
mkdir -p "$work_directory/alone"
cp "$compiler" "$work_directory/alone/jsn"
check_copy "$work_directory/alone/jsn" "copied alone into an empty folder"

#
# jsn copied into a bin folder with an empty lib folder beside it, as ~/.local/bin and
# ~/.local/lib are.
#
mkdir -p "$work_directory/local/bin" "$work_directory/local/lib"
cp "$compiler" "$work_directory/local/bin/jsn"
check_copy "$work_directory/local/bin/jsn" "copied into a bin folder with an empty lib folder beside it"

#
# A folder holding only a symbolic link to the copy in the empty folder.
#
mkdir -p "$work_directory/linked"
ln -s "$work_directory/alone/jsn" "$work_directory/linked/jsn"
check_copy "$work_directory/linked/jsn" "run through a symbolic link to the copy in the empty folder"

if [ "$failures" -ne 0 ]; then
  echo "FAIL: $failures checks of the self-contained compiler failed." >&2
  exit 1
fi
echo "PASS: jsn compiled hello.ts, which printed Hello, world!, and wrote an executable for" \
  "every target from each folder, with no other file beside it."
