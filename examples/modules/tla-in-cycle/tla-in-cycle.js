//
// Top-level await inside a cycle of imports. This module imports a.js, which is in a cycle with
// b.js, and then c.js. b.js runs first and waits for a timer at its top level. While it waits, c.js,
// which waits for nothing, runs. a.js runs only once b.js has finished, as it depends on b.js, and
// this module runs last, once both a.js and c.js have.
//

import { readFromA } from "./lib/a.js"
import { cLabel } from "./lib/c.js"

console.log("tla-in-cycle.js start")
console.log(`tla-in-cycle.js: a.js read from b.js: ${readFromA}`)
console.log(`tla-in-cycle.js: c.js gave: ${cLabel}`)
console.log("tla-in-cycle.js end")
