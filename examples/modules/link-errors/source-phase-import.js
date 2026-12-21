//
// A link error: a source phase import of a JavaScript module. Such a module has no source phase
// object, so linking fails before any module runs, and nothing is printed, not even by the module
// imported. node throws a SyntaxError (ERR_SOURCE_PHASE_NOT_DEFINED) and exits with code 1. jsn
// finds the error when it compiles the program, and refuses to compile it.
//

import source exportsOneName from "./lib/exports-one-name.js"

console.log(`never printed: ${exportsOneName}`)
