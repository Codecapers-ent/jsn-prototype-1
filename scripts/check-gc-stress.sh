#!/usr/bin/env bash
#
# The collector's stress check: builds jsn with -Dgc-stress, whose runtime runs a whole collection
# before every n-th heap allocation and spoils every cell a sweep frees, and runs every smoke test
# and a share of JavaScript conformance with it. A value the collector cannot reach from a root is
# freed at the next allocation and its cell overwritten, so a holder that fails to keep a value
# shows as wrong output or a crash where the normal build, which collects every 8 MiB or more,
# would rarely show it. docs/garbage-collection.md, "Testing the collector", explains it.
#
# GC_STRESS_INTERVAL sets n: 97 by default, the fast mode, a collection before every 97th
# allocation, thousands of times more often than the normal build; 1 is the full mode, a
# collection before every allocation, which is thorough but takes some programs, such as an
# Express app, longer than an hour. 97 is prime, so the collections do not fall in step with a
# program's own pattern of allocations.
#
# Usage: scripts/check-gc-stress.sh <result-directory> [<share> [<smoke-test-to-leave-out>...]]
#
# <share> is the share of conformance to run, as CONFORMANCE_SHARD takes it, <i>/<n> (default
# 1/50), "all" for every test, or "none" for none, as `test-everything.sh --only gc-stress` runs
# it, since local runs leave JavaScript conformance to CI. The share is run with the stress build and with
# zig-out/bin/jsn, which the script builds first with plain `zig build`, and a test that passes
# with the normal build but not with the stress build fails the check. Each <smoke-test-to-leave-out> is passed to test-examples.sh, as
# CI leaves out test-targets, which only runs by hand there.
#

set -euo pipefail

if [ "$#" -lt 1 ]; then
  echo "Usage: scripts/check-gc-stress.sh <result-directory> [<share> [<smoke-test-to-leave-out>...]]" >&2
  echo "Builds jsn with -Dgc-stress into <result-directory>/build, runs every smoke test and the" >&2
  echo "share of conformance (default 1/50, all or none) with it, and fails on any difference that" >&2
  echo "the stress build alone shows. GC_STRESS_INTERVAL sets how many allocations come between" >&2
  echo "collections: 97 by default, 1 for a collection at every allocation." >&2
  exit 2
fi
source "$(dirname "$0")/test-target-lib.sh"
# The suites inside take their times from the stress check's own file of targets, since every one
# of them runs far slower when the runtime collects at every allocation.
repository_root=$(cd "$(dirname "$0")/.." && pwd)
export JSN_TEST_TARGETS_FILE="${JSN_TEST_TARGETS_FILE:-$repository_root/scripts/test-targets-gc-stress.tsv}"
run_within_target gc-stress "$0" "$@"

mkdir -p "$1"
result_directory=$(cd "$1" && pwd)
share=${2:-1/50}
left_out=("${@:3}")
interval=${GC_STRESS_INTERVAL:-97}
if ! [[ "$interval" =~ ^[1-9][0-9]*$ ]]; then
  echo "FAIL: GC_STRESS_INTERVAL must be a whole number of 1 or more, not $interval." >&2
  exit 1
fi
if [ "$share" != all ] && [ "$share" != none ] && ! [[ "$share" =~ ^[1-9][0-9]*/[1-9][0-9]*$ ]]; then
  echo "FAIL: The share must be <i>/<n>, all or none, not $share." >&2
  exit 1
fi

echo "=== Building jsn and the stress build, which collects at every ${interval}. allocation"
(cd "$repository_root" && zig build)
env -u JSN_RUNTIME_PACKAGES zig build --build-file "$repository_root/build.zig" \
  -Dgc-stress="$interval" --prefix "$result_directory/build"
stress_compiler="$result_directory/build/bin/jsn"

failed=0
echo "=== Every smoke test with the stress build"
# A run with collections this often takes many times longer than a normal one.
if ! JSN_SMOKE_TIME_LIMIT=${JSN_SMOKE_TIME_LIMIT:-900} \
  bash "$repository_root/scripts/test-examples.sh" "$stress_compiler" "$result_directory/examples" \
    ${left_out[@]+"${left_out[@]}"}; then
  failed=1
fi

if [ "$share" = none ]; then
  if [ "$failed" -ne 0 ]; then
    echo "FAIL: The stress build showed a difference the normal build does not." >&2
    exit 1
  fi
  echo "PASS: Every smoke test behaved the same with the stress build."
  source "$repository_root/scripts/baseline-lib.sh"
  record_baseline gc-stress
  exit 0
fi
echo "=== JavaScript conformance, share $share, with each build"
conformance_share=()
if [ "$share" != all ]; then
  conformance_share=(env "CONFORMANCE_SHARD=$share")
fi
for build in normal stress; do
  compiler="$repository_root/zig-out/bin/jsn"
  if [ "$build" = stress ]; then
    compiler=$stress_compiler
  fi
  TEST262_TIMEOUT=${TEST262_TIMEOUT:-300} "${conformance_share[@]}" \
    bash "$repository_root/scripts/check-conformance.sh" "$compiler" "$result_directory/conformance-$build"
done
# results.tsv holds a line for each test, its status third and its path sixth.
awk -F'\t' '$3 == "PASS" { print $6 }' "$result_directory/conformance-normal/results.tsv" | LC_ALL=C sort > "$result_directory/passed-normal.txt"
awk -F'\t' '$3 == "PASS" { print $6 }' "$result_directory/conformance-stress/results.tsv" | LC_ALL=C sort > "$result_directory/passed-stress.txt"
LC_ALL=C comm -23 "$result_directory/passed-normal.txt" "$result_directory/passed-stress.txt" > "$result_directory/conformance-differences.txt"
if [ -s "$result_directory/conformance-differences.txt" ]; then
  echo "FAIL: $(wc -l < "$result_directory/conformance-differences.txt") conformance tests pass with the normal build and not with the stress build:" >&2
  head -n 50 "$result_directory/conformance-differences.txt" >&2
  echo "Their output is in $result_directory/conformance-stress." >&2
  failed=1
else
  echo "PASS: Every conformance test of the share that passes with the normal build passes with the stress build ($(wc -l < "$result_directory/passed-stress.txt") tests)."
fi

if [ "$failed" -ne 0 ]; then
  echo "FAIL: The stress build showed a difference the normal build does not." >&2
  exit 1
fi
echo "PASS: Every smoke test and the conformance share behaved the same with the stress build."
source "$repository_root/scripts/baseline-lib.sh"
record_baseline gc-stress
