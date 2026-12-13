#!/usr/bin/env bash
#
# Smoke test: compiles examples/hello.js with the jsn compiler given as the first argument once for
# every target, with --target, and checks that each executable's headers name the file format and
# processor of its target. It also checks that the compiler refuses an unknown target with exit
# code 2. The smoke tests of the examples run the executables for the platform they run on.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-targets.sh <compiler>" >&2
  echo "Compiles examples/hello.js with <compiler> for every target and checks each executable's headers." >&2
  exit 2
fi
compiler=$1

repository_root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$repository_root/tmp"
work_directory=$(mktemp -d "$repository_root/tmp/test-targets.XXXXXX")
trap 'rm -rf "$work_directory"' EXIT

#
# Prints `count` bytes of `file` from byte `offset` as lowercase hex with no spaces, in file order,
# so a check can compare them with the bytes a header must hold.
#
#   $1  the file
#   $2  the offset of the first byte
#   $3  the number of bytes
#
read_hex() {
  local file=$1
  local offset=$2
  local count=$3

  od -A n -t x1 -j "$offset" -N "$count" "$file" | tr -d ' \n'
}

#
# Fails the test with a message naming the target when `actual` is not `expected`.
#
#   $1  the target
#   $2  what was read, for the message
#   $3  the bytes read, as hex
#   $4  the bytes expected, as hex
#
check_bytes() {
  local target=$1
  local what=$2
  local actual=$3
  local expected=$4

  if [ "$actual" != "$expected" ]; then
    echo "FAIL: The $target executable's $what is $actual instead of $expected." >&2
    exit 1
  fi
}

#
# Each target with the bytes its headers must hold. ELF: the magic number, then the 16-bit
# machine at offset 18. Mach-O: the 32-bit magic number 0xfeedfacf, then the 32-bit CPU type,
# both little-endian. PE: the machine follows the 4-byte PE signature at the offset in e_lfanew.
#
for target in x86_64-linux aarch64-linux x86_64-macos aarch64-macos x86_64-windows aarch64-windows; do
  executable="$work_directory/hello-$target"
  if ! "$compiler" --target "$target" "$repository_root/examples/hello.js" "$executable"; then
    echo "FAIL: The compiler could not compile examples/hello.js for $target." >&2
    exit 1
  fi
  case "$target" in
    x86_64-linux)
      check_bytes "$target" "magic number" "$(read_hex "$executable" 0 4)" 7f454c46
      check_bytes "$target" "machine" "$(read_hex "$executable" 18 2)" 3e00
      ;;
    aarch64-linux)
      check_bytes "$target" "magic number" "$(read_hex "$executable" 0 4)" 7f454c46
      check_bytes "$target" "machine" "$(read_hex "$executable" 18 2)" b700
      ;;
    x86_64-macos)
      check_bytes "$target" "magic number" "$(read_hex "$executable" 0 4)" cffaedfe
      check_bytes "$target" "CPU type" "$(read_hex "$executable" 4 4)" 07000001
      ;;
    aarch64-macos)
      check_bytes "$target" "magic number" "$(read_hex "$executable" 0 4)" cffaedfe
      check_bytes "$target" "CPU type" "$(read_hex "$executable" 4 4)" 0c000001
      ;;
    x86_64-windows | aarch64-windows)
      check_bytes "$target" "DOS magic number" "$(read_hex "$executable" 0 2)" 4d5a
      pe_offset_hex=$(read_hex "$executable" 60 4)
      pe_offset=$((16#${pe_offset_hex:6:2}${pe_offset_hex:4:2}${pe_offset_hex:2:2}${pe_offset_hex:0:2}))
      check_bytes "$target" "PE signature" "$(read_hex "$executable" "$pe_offset" 4)" 50450000
      if [ "$target" = x86_64-windows ]; then
        check_bytes "$target" "machine" "$(read_hex "$executable" $((pe_offset + 4)) 2)" 6486
      else
        check_bytes "$target" "machine" "$(read_hex "$executable" $((pe_offset + 4)) 2)" 64aa
      fi
      ;;
  esac
done

set +e
"$compiler" --target x86_64-plan9 "$repository_root/examples/hello.js" \
  "$work_directory/unknown" 2> "$work_directory/unknown-target.txt"
exit_code=$?
set -e
if [ "$exit_code" -ne 2 ]; then
  echo "FAIL: The compiler gave exit code $exit_code instead of 2 for an unknown target." >&2
  exit 1
fi

echo "PASS: examples/hello.js compiled for every target, each with its own headers."
