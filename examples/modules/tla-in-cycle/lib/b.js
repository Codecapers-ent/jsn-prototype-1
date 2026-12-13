//
// Half of a cycle of imports with a.js, with an await at its top level. When a.js is imported first,
// this module runs first and waits for a timer, and a.js runs only once it has finished. Run alone
// as the entry, a.js runs first instead, since a.js does not wait for anything, and this module
// reads the value of a.js after its await.
//

import * as a from "./a.js"

console.log("b.js start, waiting for a timer")

//
// The value this module sets after its await.
//
export let waitedValue = "not set yet"

await new Promise((resolve) => setTimeout(resolve, 20))
waitedValue = "set after the await"

//
// Reads the export of a.js, or names the error the read threw when a.js has not run yet.
//
function readA() {
  try {
    return a.readFromA
  } catch (error) {
    return `a ${error.name}, as a.js has not run yet`
  }
}

console.log(`b.js: after the await, a.js gives: ${readA()}`)
console.log("b.js end")
