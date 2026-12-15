#!/usr/bin/env bash
#
# Installs TypeScript, whose compiler scripts/check-compat-typescript.sh uses to turn each
# TypeScript check into the JavaScript node runs as the reference, into a directory with npm. The
# version is pinned to 6.0.3, the last release with the compiler's JavaScript API, and the release
# whose conformance tests the check takes, so every run makes the same JavaScript. The default
# directory is tmp/node-tools in the repository, which git ignores.
#

set -euo pipefail

typescript_version=6.0.3

if [ "$#" -gt 1 ] || [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  echo "Usage: scripts/install-typescript.sh [<directory>]" >&2
  echo "Installs typescript@$typescript_version with npm into <directory>/node_modules." >&2
  echo "The default <directory> is tmp/node-tools in the repository." >&2
  exit 2
fi
if ! command -v npm > /dev/null; then
  echo "FAIL: Installing TypeScript needs npm, and npm is not on the PATH. Install node v24" \
    "(https://nodejs.org), which comes with npm, and run this again." >&2
  exit 1
fi

repository_root=$(cd "$(dirname "$0")/.." && pwd)
directory=${1:-$repository_root/tmp/node-tools}
mkdir -p "$directory"
npm install --prefix "$directory" --no-audit --no-fund "typescript@$typescript_version"
echo "Installed typescript@$typescript_version in $directory/node_modules/typescript"
