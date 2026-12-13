//
// A link error: this module imports a name that lib/two-star-exports.js gets from two `export *`
// declarations, from two modules that each export a binding of that name. The name is ambiguous,
// so linking fails before any module runs. node throws a SyntaxError and exits with code 1. jsn
// finds the error when it compiles the program, and refuses to compile it.
//

import { sharedName } from "./lib/two-star-exports.js"

console.log(`never printed: ${sharedName}`)
