#!/usr/bin/env bash
#
# Runs the Express 5 app in examples/web/express: copies it to tmp/express in the repository,
# which git ignores, installs the packages its package-lock.json pins there with npm ci, compiles
# app.js with the jsn compiler given as the first argument, runs the executable and node on it,
# and checks that both print the same and exit with the same code. Needs npm and the network for
# the install.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-express.sh <compiler>" >&2
  echo "Installs Express 5 for examples/web/express, compiles its app with <compiler>, runs it" >&2
  echo "and checks its output and exit code against node's." >&2
  exit 2
fi
if ! command -v npm > /dev/null; then
  echo "FAIL: The Express test needs npm, and npm is not on the PATH. Install node v26" \
    "(https://nodejs.org), which comes with npm, and run this again." >&2
  exit 1
fi

repository_root=$(cd "$(dirname "$0")/.." && pwd)
compiler=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
work=$repository_root/tmp/express
mkdir -p "$work"
cp -R "$repository_root/examples/web/express/." "$work/"
(cd "$work" && npm ci --no-audit --no-fund > npm.log 2>&1) || {
  cat "$work/npm.log" >&2
  echo "FAIL: npm could not install the packages of examples/web/express." >&2
  exit 1
}
node_status=0
(cd "$work" && node app.js > node.txt 2>&1) || node_status=$?
"$compiler" "$work/app.js" "$work/app" > "$work/compile.log" 2>&1 || {
  cat "$work/compile.log" >&2
  echo "FAIL: jsn could not compile examples/web/express/app.js." >&2
  exit 1
}
jsn_status=0
(cd "$work" && ./app > jsn.txt 2>&1) || jsn_status=$?
if ! diff -u --label node "$work/node.txt" --label jsn "$work/jsn.txt"; then
  echo "FAIL: examples/web/express/app.js printed differently from node (differences above)." >&2
  exit 1
fi
if [ "$node_status" -ne "$jsn_status" ]; then
  echo "FAIL: examples/web/express/app.js exited with $jsn_status, and node with $node_status." >&2
  exit 1
fi
echo "PASS: examples/web/express/app.js, an Express 5 app, behaved exactly like node (exit code $jsn_status)."
