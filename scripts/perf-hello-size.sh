#!/usr/bin/env bash
#
# Performance test: compiles hello world, `console.log("Hello, world!")`, as an ES module and as
# CommonJS for every target with the jsn compiler given as the first argument and checks that each
# executable is under 1 MB (1,000,000 bytes), so tree shaking keeps what a small program does not
# use out of it (docs/tree-shaking.md).
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/perf-hello-size.sh <compiler>" >&2
  echo "Compiles hello world for every target with <compiler> and checks each executable's size." >&2
  exit 2
fi
source "$(dirname "$0")/perf-test-lib.sh"
perf_test_start hello-size

#
# Under 1 MB: the largest size that meets the target, in bytes.
#
size_target_bytes=999999

printf 'console.log("Hello, world!");\n' > "$perf_work_directory/hello.mjs"
printf 'console.log("Hello, world!");\n' > "$perf_work_directory/hello.js"
largest=0
for target in x86_64-linux aarch64-linux x86_64-macos aarch64-macos x86_64-windows; do
  for program in hello.mjs hello.js; do
    output="$perf_work_directory/$target-$program"
    "$1" --target "$target" "$perf_work_directory/$program" "$output" > /dev/null
    size=$(wc -c < "$output" | tr -d ' ')
    perf_check "Size of $program for $target" "$size" "$size_target_bytes" bytes
    if [ "$size" -gt "$largest" ]; then
      largest=$size
    fi
  done
done
perf_test_finish "Hello world is at most $largest bytes on every target."
