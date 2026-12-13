#!/usr/bin/env bash
#
# Smoke test: compiles examples/hello.js with the jsn compiler given as the first argument once for
# every target, with --target, and checks that each executable's headers name the file format and
# processor of its target. For the target of the machine it runs on, it also runs the example
# under node and checks that the executable written with --target behaves exactly like node, through
# smoke_test_compare_with_node in scripts/smoke-test-lib.sh. Last, it checks that the compiler
# refuses an unknown target, and aarch64-windows, which it no longer supports, with exit code 2.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-targets.sh <compiler>" >&2
  echo "Compiles examples/hello.js with <compiler> for every target, checks each executable's" >&2
  echo "headers and checks that the one for this machine behaves exactly like node." >&2
  exit 2
fi
compiler=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")

repository_root=$(cd "$(dirname "$0")/.." && pwd)
source "$repository_root/scripts/smoke-test-lib.sh"
smoke_test_require_node || exit 1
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
# Prints the jsn target of the machine the test runs on, from uname: Linux, Darwin for macOS, and
# MINGW or MSYS for Git Bash on Windows; x86_64, or aarch64 or arm64 for the 64-bit Arm processor.
# Prints nothing when jsn has no target for the machine.
#
host_target() {
  local processor
  case "$(uname -m)" in
    x86_64 | amd64) processor=x86_64 ;;
    aarch64 | arm64) processor=aarch64 ;;
    *) return 0 ;;
  esac
  case "$(uname -s)" in
    Linux*) echo "$processor-linux" ;;
    Darwin*) echo "$processor-macos" ;;
    MINGW* | MSYS*)
      if [ "$processor" = x86_64 ]; then
        echo x86_64-windows
      fi
      ;;
  esac
}

host=$(host_target)
if [ -z "$host" ]; then
  echo "FAIL: jsn has no target for this machine ($(uname -s) on $(uname -m)), so no executable" \
    "can run here to compare with node." >&2
  exit 1
fi

#
# Each target with the bytes its headers must hold. ELF: the magic number, then the 16-bit
# machine at offset 18. Mach-O: the 32-bit magic number 0xfeedfacf, then the 32-bit CPU type,
# both little-endian. PE: the machine follows the 4-byte PE signature at the offset in e_lfanew.
#
for target in x86_64-linux aarch64-linux x86_64-macos aarch64-macos x86_64-windows; do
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
    x86_64-windows)
      check_bytes "$target" "DOS magic number" "$(read_hex "$executable" 0 2)" 4d5a
      pe_offset_hex=$(read_hex "$executable" 60 4)
      pe_offset=$((16#${pe_offset_hex:6:2}${pe_offset_hex:4:2}${pe_offset_hex:2:2}${pe_offset_hex:0:2}))
      check_bytes "$target" "PE signature" "$(read_hex "$executable" "$pe_offset" 4)" 50450000
      check_bytes "$target" "machine" "$(read_hex "$executable" $((pe_offset + 4)) 2)" 6486
      ;;
  esac
done

#
# The compiler the comparison calls writes the executable with --target and this machine's target,
# so the program that runs is the one the loop above checked the headers of.
#
target_compiler="$work_directory/compile-for-$host"
printf '#!/usr/bin/env bash\nexec "%s" --target %s "$@"\n' "$compiler" "$host" \
  > "$target_compiler"
chmod +x "$target_compiler"
if ! smoke_test_compare_with_node "$target_compiler" "$repository_root/examples/hello.js" \
  "$work_directory/comparison"; then
  echo "FAIL: The executable written with --target $host did not behave like node." >&2
  exit 1
fi

for unsupported_target in x86_64-plan9 aarch64-windows; do
  set +e
  "$compiler" --target "$unsupported_target" "$repository_root/examples/hello.js" \
    "$work_directory/unsupported" 2> "$work_directory/unsupported-target.txt"
  exit_code=$?
  set -e
  if [ "$exit_code" -ne 2 ]; then
    echo "FAIL: The compiler gave exit code $exit_code instead of 2 for the target" \
      "$unsupported_target, which it does not support." >&2
    exit 1
  fi
done

echo "PASS: examples/hello.js compiled for every target, each with its own headers, and the" \
  "executable for $host behaved exactly like node."
