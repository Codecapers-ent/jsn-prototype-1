// Behaviour: node:module and import.meta
//
// Reads import.meta.dirname and import.meta.filename, and loads JSON with createRequire.
//

import { createRequire, isBuiltin } from "node:module"
import { basename } from "node:path"

console.log(basename(import.meta.dirname), basename(import.meta.filename))
const require = createRequire(import.meta.url)
console.log(require("../../package.json").type, isBuiltin("node:fs"), isBuiltin("left-pad"))
