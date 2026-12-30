#!/usr/bin/env bash
#
# Installs the npm packages that the programs of the getting started guides use into a directory:
# picocolors, and Hono with its Node.js server. The versions are pinned, so every run of
# scripts/test-getting-started.sh, which calls this, compiles the same code. No install script of a
# package runs. The default directory is tmp/guide-packages in the repository, which git ignores.
#

set -euo pipefail

picocolors_version=1.1.1
hono_version=5.0.6
hono_node_server_version=2.2.0

if [ "$#" -gt 1 ] || [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  echo "Usage: scripts/install-guide-packages.sh [<directory>]" >&2
  echo "Installs the packages the getting started guides use with npm into" >&2
  echo "<directory>/node_modules. The default <directory> is tmp/guide-packages." >&2
  exit 2
fi
if ! command -v npm > /dev/null; then
  echo "FAIL: Installing the guides' packages needs npm, and npm is not on the PATH. Install node" \
    "v26 (https://nodejs.org), which comes with npm, and run this again." >&2
  exit 1
fi

repository_root=$(cd "$(dirname "$0")/.." && pwd)
directory=${1:-$repository_root/tmp/guide-packages}
versions="picocolors@$picocolors_version hono@$hono_version"
versions="$versions @hono/node-server@$hono_node_server_version"
if [ "$(cat "$directory/versions.txt" 2> /dev/null)" = "$versions" ]; then
  echo "The guides' packages are already in $directory/node_modules"
  exit 0
fi
mkdir -p "$directory"
npm install --prefix "$directory" --no-audit --no-fund --ignore-scripts \
  "picocolors@$picocolors_version" "hono@$hono_version" \
  "@hono/node-server@$hono_node_server_version"
printf '%s\n' "$versions" > "$directory/versions.txt"
echo "Installed $versions in $directory/node_modules"
