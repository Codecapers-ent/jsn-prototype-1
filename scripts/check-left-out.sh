#!/usr/bin/env bash
#
# Builds the test version of jsn, whose runtime defines in place of each member the linker left
# out one that stops the program with exit code 70 when it is used (`zig build -Dcheck-left-out`),
# and runs every smoke test with it. Each smoke test checks its examples against node, so a
# member that tree shaking left out but a program reads shows as a failed example, even where the
# program's output would not have changed (docs/tree-shaking.md, "Testing").
#
set -euo pipefail
# Fails when the suite runs past its target time (scripts/test-targets.tsv).
source "$(dirname "$0")/test-target-lib.sh"
run_within_target left-out-check "$0" "$@"
if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/check-left-out.sh <result-directory>" >&2
  echo "Builds jsn with -Dcheck-left-out into <result-directory>/build and runs every smoke test" >&2
  echo "with it." >&2
  exit 2
fi
repository_root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$1"
result_directory=$(cd "$1" && pwd)
# The test version builds its own runtime packages, never the ones CI hands its jobs.
env -u JSN_RUNTIME_PACKAGES zig build --build-file "$repository_root/build.zig" -Dcheck-left-out \
  --prefix "$result_directory/build"
bash "$repository_root/scripts/test-examples.sh" "$result_directory/build/bin/jsn" \
  "$result_directory/examples"
