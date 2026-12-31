#!/usr/bin/env bash
#
# Smoke test of modules reached through symbolic links. Makes a folder of modules with links to
# files and folders among them, since a link in the repository itself becomes a plain file in a
# checkout on Windows, and checks each entry module there against node v26, live: a module reached
# through a link and through its own path is one module, named by its own path, whether an import, a
# require or a specifier worked out as the program runs names it, and so is an entry module that is
# itself a link. A file named by its absolute path, by a file: URL and by a relative path is one module
# too. Git Bash on Windows makes copies in place of links unless it is asked for the system's own
# links, and where those are not allowed node and jsn both have a module for each copy.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-modules-symbolic-links.sh <compiler>" >&2
  echo "Makes modules with symbolic links among them, compiles them with <compiler>, runs them" >&2
  echo "and checks that they behave exactly like node v26." >&2
  exit 2
fi
compiler=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
source "$(dirname "$0")/smoke-test-lib.sh"
smoke_test_require_node || exit 1
smoke_test_make_work_directory

export MSYS=winsymlinks:native
folder="$smoke_test_work_directory/modules"
mkdir -p "$folder/real/node_modules/helper"
cd "$folder"
printf '%s\n' '{ "type": "module" }' > package.json
printf '%s\n' '{ "type": "module", "exports": "./index.js" }' > real/node_modules/helper/package.json
printf '%s\n' 'export const helped = "helper beside the real file"' > real/node_modules/helper/index.js
cat > real/counter.js <<'END'
import { helped } from "helper"
console.log(`counter.js runs as ${import.meta.url.split("/").slice(-2).join("/")}, ${helped}`)
export const counter = { count: 0 }
END
cat > real/shared.cjs <<'END'
console.log(`shared.cjs runs as ${__filename.split(/[\\/]/).slice(-2).join("/")}`)
module.exports = { name: "shared" }
END
ln -s real linked
ln -s real/counter.js counter-link.js
cat > main.js <<'END'
import * as real from "./real/counter.js"
import * as throughFolder from "./linked/counter.js"
import * as throughFile from "./counter-link.js"
console.log(`one module through a linked folder: ${real === throughFolder}`)
console.log(`one module through a linked file: ${real === throughFile}`)
const folder = "./lin" + "ked/"
console.log(`one module through a computed specifier: ${real === (await import(folder + "counter.js"))}`)
console.log(`main.js is ${import.meta.url.split("/").at(-1)}`)
END
cat > require.cjs <<'END'
const real = require("./real/shared.cjs")
console.log(`one module through a linked folder: ${real === require("./linked/shared.cjs")}`)
const folder = "./lin" + "ked/"
console.log(`one module through a computed require: ${real === require(folder + "shared.cjs")}`)
console.log(`resolved to ${require.resolve("./linked/shared.cjs").split(/[\\/]/).slice(-2).join("/")}`)
END
ln -s main.js entry-link.js
# Git Bash has a path of its own for a Windows folder, which only pwd -W gives as Windows does. A
# path without the drive is on the drive of the module that imports it.
windows_folder=$(pwd -W 2>/dev/null || pwd)
cat > absolute.js <<END
import * as relative from "./real/counter.js"
import * as absolute from "${windows_folder#[A-Za-z]:}/real/counter.js"
import * as url from "file:///${windows_folder#/}/real/counter.js"
console.log(\`one module through an absolute path: \${relative === absolute}\`)
console.log(\`one module through a file: URL: \${relative === url}\`)
END

failure_count=0
# The entry file's path is relative here, so the modules have relative paths while they compile.
"$compiler" absolute.js "$smoke_test_work_directory/absolute"
if diff <(node absolute.js 2>&1) <("$smoke_test_work_directory/absolute" 2>&1); then
  echo "PASS: absolute.js, compiled from a relative path, printed what node prints."
else
  echo "FAIL: absolute.js, compiled from a relative path, printed something else than node." >&2
  failure_count=$((failure_count + 1))
fi
for entry in main.js require.cjs entry-link.js; do
  smoke_test_compare_with_node "$compiler" "$folder/$entry" \
    "$smoke_test_work_directory/results-$entry" || failure_count=$((failure_count + 1))
done
if [ "$failure_count" -ne 0 ]; then
  echo "FAIL: $failure_count of the 4 programs with symbolic links did not behave like node." >&2
  exit 1
fi
echo "PASS: The programs with symbolic links behaved exactly like node."
