//
// A link error: this module imports a name that lib/exports-one-name.js does not export. Linking
// fails before any module runs, so nothing is printed, not even by the module imported. node throws
// a SyntaxError and exits with code 1. jsn finds the error when it compiles the program, and
// refuses to compile it.
//

import { missingName } from "./lib/exports-one-name.js"

console.log(`never printed: ${missingName}`)
