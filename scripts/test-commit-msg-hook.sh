#!/usr/bin/env bash
#
# Smoke test of .githooks/commit-msg, the hook that wants a `Graph: <part>: ...` line for each
# part of src/runtime/graph.zon a commit changes (docs/runtime-graph.md). It makes a scratch git
# repository in a new temporary folder, never this one, commits a graph there and runs the hook
# on changes to it with messages that have and lack the lines. It takes the compiler as its first
# argument, as every smoke test does, and does not use it.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-commit-msg-hook.sh <compiler>" >&2
  exit 2
fi
repository_root=$(cd "$(dirname "$0")/.." && pwd)
hook="$repository_root/.githooks/commit-msg"
# Git exports these to hooks, and a run from inside one would act on this repository.
unset GIT_INDEX_FILE GIT_DIR GIT_WORK_TREE GIT_PREFIX
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
cd "$scratch"
git init -q .
git config user.email "test@example.invalid"
git config user.name "Test"
mkdir -p src/runtime
write_graph() {
  printf '%s\n' '.{' \
    '    .{' '        .part = "startup",' '        .needs = .{' '            "runtime",' '        },' '    },' \
    '    .{' '        .part = "builtins/json",' '        .needs = .{' "            \"$1\"," '        },' '    },' \
    '}' > src/runtime/graph.zon
}
write_graph "builtins/array"
git add src/runtime/graph.zon

failures=0
expect() {
  local want="$1" text="$2" status=0
  printf '%s\n' "$text" > message.txt
  bash "$hook" message.txt > hook.log 2>&1 || status=$?
  if [ "$want" = pass ] && [ "$status" -ne 0 ]; then
    echo "FAIL: the hook refused a message it should take: $text" >&2
    cat hook.log >&2
    failures=$((failures + 1))
  elif [ "$want" = refuse ] && [ "$status" -eq 0 ]; then
    echo "FAIL: the hook took a message it should refuse: $text" >&2
    failures=$((failures + 1))
  fi
}

# The commit that adds the file needs one Graph: all: line.
expect refuse "Add the graph"
expect pass "Add the graph

Graph: all: the first listing, made by zig build runtime-graph"
git commit -q -m "Add the graph" -m "Graph: all: the first listing"

# Nothing staged in the graph: any message passes.
expect pass "Change something else"
# The entry for builtins/json changes.
write_graph "builtins/number-format"
git add src/runtime/graph.zon
expect refuse "Change the graph"
expect refuse "Change the graph

Graph: startup: not the part that changed"
expect pass "Change the graph

Graph: builtins/json: it now needs number-format, since stringify formats numbers"

if [ "$failures" -ne 0 ]; then
  echo "FAIL: commit-msg hook: $failures case(s) failed." >&2
  exit 1
fi
echo "PASS: commit-msg hook"
