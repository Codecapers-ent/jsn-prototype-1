#!/usr/bin/env bash
#
# Runs every build and test target whose watched files changed since it last passed, as
# what-changed decides from what-changed.yaml: the compile, the unit tests, the coverage check,
# the smoke tests, the performance tests, the parser check, the compatibility checklists and the
# JavaScript conformance checklist. With --all it runs every target that can run on this machine.
# Each target's command records its own what-changed baseline only when it passes, so a failed
# target runs again next time. It stops at the first target that fails, with that target's exit
# code. The pre-commit hook in .githooks runs it; docs/what-changed.md explains the set-up.
#
# It needs zig, node v26 (with npm), git, jq and what-changed on the PATH, as mise.toml pins
# them, and kcov for the coverage check on Linux.
#

set -euo pipefail

if [ "$#" -gt 1 ] || { [ "$#" -eq 1 ] && [ "$1" != "--all" ]; }; then
  echo "Usage: scripts/run-changed.sh [--all]" >&2
  echo "Runs the build and test targets whose files changed since they last passed, or every" >&2
  echo "target with --all, and records each target's baseline when it passes." >&2
  exit 2
fi
repository_root=$(cd "$(dirname "$0")/.." && pwd)
cd "$repository_root"

if ! command -v what-changed > /dev/null; then
  echo "FAIL: what-changed is not on the PATH. Run 'mise install', which installs the version" \
    "mise.toml pins, and run this again." >&2
  exit 1
fi

#
# The parser check reads acorn and the test262-parser-tests package from /tmp/acorncheck and
# Test262 from /tmp/test262, as its .md file says; this installs what is missing, Test262 at the
# commit the conformance checklist pins.
#
prepare_parser_check() {
  if [ ! -d /tmp/acorncheck/node_modules/acorn ] ||
    [ ! -d /tmp/acorncheck/node_modules/test262-parser-tests ]; then
    mkdir -p /tmp/acorncheck
    npm install --prefix /tmp/acorncheck --no-audit --no-fund acorn test262-parser-tests > /dev/null
  fi
  cp scripts/acorn-tree.mjs /tmp/acorncheck/tree.mjs
  if [ ! -d /tmp/test262 ]; then
    local commit
    commit=$(sed -n 's/^test262_commit=//p' scripts/check-conformance.sh)
    git init -q /tmp/test262
    git -C /tmp/test262 fetch -q --depth 1 https://github.com/tc39/test262 "$commit"
    git -C /tmp/test262 checkout -q FETCH_HEAD
  fi
}

#
# Runs one target's command, which records the target's baseline when it passes.
#
run_target() {
  case "$1" in
    compile)
      zig build && what-changed baseline capture compile
      ;;
    unit-tests)
      scripts/test-unit.sh tmp/unit-tests && what-changed baseline capture unit-tests
      ;;
    coverage)
      # The 90% CI requires, rather than the every-line default of a local run.
      COVERAGE_MINIMUM_PERCENT=90 scripts/test-coverage.sh tmp/coverage &&
        what-changed baseline capture coverage
      ;;
    smoke-tests)
      zig build && scripts/install-acorn.sh > /dev/null && scripts/install-typescript.sh > /dev/null &&
        scripts/test-examples.sh zig-out/bin/jsn tmp/examples &&
        what-changed baseline capture smoke-tests
      ;;
    performance-tests)
      # The targets CI holds the compiler to, which allow for a shared machine, rather than
      # the targets of a quiet one that a local run otherwise keeps.
      zig build -Doptimize=ReleaseFast --prefix tmp/release &&
        PERF_TIME_FACTOR=20 PERF_MEMORY_FACTOR=1.5 \
          scripts/test-performance.sh tmp/release/bin/jsn tmp/performance &&
        what-changed baseline capture performance-tests
      ;;
    parser-check)
      zig build -Doptimize=ReleaseFast --prefix tmp/release && prepare_parser_check &&
        scripts/check-test262-parser.sh tmp/release/bin/jsn tmp/test262-parser &&
        what-changed baseline capture parser-check
      ;;
    compat-esm)
      zig build && scripts/check-compat-esm.sh zig-out/bin/jsn tmp/compat-esm &&
        what-changed baseline capture compat-esm
      ;;
    compat-stdlib)
      zig build && scripts/check-compat-stdlib.sh zig-out/bin/jsn tmp/compat-stdlib &&
        what-changed baseline capture compat-stdlib
      ;;
    compat-node)
      zig build && scripts/check-compat-node.sh zig-out/bin/jsn tmp/compat-node &&
        what-changed baseline capture compat-node
      ;;
    compat-typescript)
      zig build && scripts/check-compat-typescript.sh zig-out/bin/jsn tmp/compat-typescript &&
        what-changed baseline capture compat-typescript
      ;;
    conformance)
      zig build && scripts/check-conformance.sh zig-out/bin/jsn tmp/compat-conformance &&
        what-changed baseline capture conformance
      ;;
    *)
      echo "FAIL: Unknown target \"$1\" in what-changed.yaml; add it to scripts/run-changed.sh." >&2
      return 1
      ;;
  esac
}

listed=$(what-changed targets)
if [ "${1:-}" = "--all" ]; then
  listed=$(what-changed targets list)
fi
targets=()
while IFS= read -r line; do
  if [ -n "$line" ]; then
    targets+=("$line")
  fi
done <<< "$listed"

if [ "${#targets[@]}" -eq 0 ]; then
  echo "Nothing to do: no target watches a file that changed since it last passed."
  exit 0
fi
echo "Targets to run: ${targets[*]}"
for target in "${targets[@]}"; do
  echo "=== $target"
  set +e
  run_target "$target"
  code=$?
  set -e
  if [ "$code" -ne 0 ]; then
    echo "FAIL: The target $target failed (exit code $code)." >&2
    exit "$code"
  fi
done
echo "PASS: Every target that had changes passed: ${targets[*]}."
