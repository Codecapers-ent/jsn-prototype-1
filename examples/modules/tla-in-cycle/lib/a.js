//
// Half of a cycle of imports with b.js. Imported first, so b.js runs before it. b.js waits for a
// timer at its top level, so this module runs only after b.js has finished, and reads the value
// that b.js set after its await. Run alone as the entry, it shows the same order: b.js, then this
// module. When b.js is the entry, this module runs first instead, and reading the value of b.js
// throws a ReferenceError, as b.js has not run yet.
//

import { waitedValue } from "./b.js"

console.log("a.js start")

//
// Reads the value of b.js, or names the error the read threw when b.js has not run yet.
//
function readB() {
  try {
    return waitedValue
  } catch (error) {
    return `a ${error.name}, as b.js has not run yet`
  }
}

//
// What this module read from b.js, which b.js set after its await.
//
export const readFromA = readB()

console.log(`a.js: the value of b.js is: ${readFromA}`)
console.log("a.js end")
