#!/usr/bin/env bash
#
# Enables the checked-in hooks in this clone by linking .githooks/pre-commit and
# .githooks/commit-msg into the clone's hooks directory, which git shares with its worktrees. It
# changes no git configuration. Run it once in each clone. docs/what-changed.md explains the
# pre-commit hook and docs/runtime-graph.md the commit-msg hook.
#

set -euo pipefail

if [ "$#" -ne 0 ]; then
  echo "Usage: scripts/install-hooks.sh" >&2
  echo "Links .githooks/pre-commit and .githooks/commit-msg into this clone's git hooks directory." >&2
  exit 2
fi
repository_root=$(cd "$(dirname "$0")/.." && pwd)
cd "$repository_root"
for hook in pre-commit commit-msg; do
  if [ ! -f ".githooks/$hook" ]; then
    echo "FAIL: .githooks/$hook is missing; run this from a checkout of the repository." >&2
    exit 1
  fi
done
hooks_directory="$(git rev-parse --git-common-dir)/hooks"
mkdir -p "$hooks_directory"
for hook in pre-commit commit-msg; do
  ln -sfn "$repository_root/.githooks/$hook" "$hooks_directory/$hook"
  echo "Installed: $hooks_directory/$hook -> $repository_root/.githooks/$hook"
done
echo "Every commit now runs scripts/test-everything.sh first, and a commit that changes"
echo "src/runtime/graph.zon needs a Graph: line for each part it changes."
