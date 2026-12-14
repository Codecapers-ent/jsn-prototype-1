//
// Imports a name that dependency.js does not export, so the module fails to link and never runs.
// Run as an entry, it ends with the SyntaxError before printing anything.
//

import { missing } from "./dependency.js"

console.log(`fails-to-link.js runs: ${missing}`)
