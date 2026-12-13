//
// A link error: this module imports a name that lib/forwards-to-b.js re-exports from
// lib/forwards-to-a.js, which re-exports it from lib/forwards-to-b.js again. Resolving the name goes
// round in a circle and finds no binding, so linking fails before any module runs. node throws a
// SyntaxError and exits with code 1. jsn finds the error when it compiles the program, and refuses
// to compile it.
//

import { circularName } from "./lib/forwards-to-b.js"

console.log(`never printed: ${circularName}`)
