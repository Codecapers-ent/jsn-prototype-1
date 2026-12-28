#!/usr/bin/env bash
#
# Enables the checked-in pre-commit hook in this clone by linking .githooks/pre-commit into the
# clone's hooks directory, which git shares with its worktrees. It changes no git configuration.
# Run it once in each clone. docs/what-changed.md explains the hook.
#

set -euo pipefail

if [ "$#" -ne 0 ]; then
  echo "Usage: scripts/install-hooks.sh" >&2
  echo "Links .githooks/pre-commit into this clone's git hooks directory." >&2
  exit 2
fi
repository_root=$(cd "$(dirname "$0")/.." && pwd)
cd "$repository_root"
if [ ! -f .githooks/pre-commit ]; then
  echo "FAIL: .githooks/pre-commit is missing; run this from a checkout of the repository." >&2
  exit 1
fi
hooks_directory="$(git rev-parse --git-common-dir)/hooks"
mkdir -p "$hooks_directory"
ln -sfn "$repository_root/.githooks/pre-commit" "$hooks_directory/pre-commit"
echo "Installed: $hooks_directory/pre-commit -> $repository_root/.githooks/pre-commit"
echo "Every commit now runs scripts/test-everything.sh first."
