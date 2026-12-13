#!/usr/bin/env bash
#
# Installs acorn, the JavaScript parser that scripts/test-syntax.sh compares the jsn parser with,
# into a directory with npm. The version is pinned to the one the syntax trees were checked with,
# so every run compares with the same parser. The default directory is tmp/node-tools in the
# repository, which git ignores and where scripts/test-syntax.sh looks for acorn by default.
#

set -euo pipefail

acorn_version=8.19.2

if [ "$#" -gt 1 ] || [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  echo "Usage: scripts/install-acorn.sh [<directory>]" >&2
  echo "Installs acorn@$acorn_version with npm into <directory>/node_modules." >&2
  echo "The default <directory> is tmp/node-tools in the repository." >&2
  exit 2
fi
if ! command -v npm > /dev/null; then
  echo "FAIL: Installing acorn needs npm, and npm is not on the PATH. Install node v22" \
    "(https://nodejs.org), which comes with npm, and run this again." >&2
  exit 1
fi

repository_root=$(cd "$(dirname "$0")/.." && pwd)
directory=${1:-$repository_root/tmp/node-tools}
mkdir -p "$directory"
npm install --prefix "$directory" --no-audit --no-fund "acorn@$acorn_version"
echo "Installed acorn@$acorn_version in $directory/node_modules/acorn"
