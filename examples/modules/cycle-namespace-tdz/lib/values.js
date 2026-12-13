//
// A module whose namespace object reader.js reads before this module has run. It imports
// reader.js, which imports it back, so when this module is reached first, reader.js runs first.
// Run alone as the entry, it shows the same: reader.js prints what it saw first, and then this
// module prints what reader.js reads from it now. When reader.js is the entry, this module runs
// first and calls the hoisted function of reader.js before reader.js has run.
//

import { readCountLater } from "./reader.js"

console.log("values.js runs")

//
// A let binding, uninitialized until this module runs.
//
export let count = 3

//
// A var binding, which is undefined, not uninitialized, before this module runs.
//
export var label = "values"

//
// A hoisted function, which can be called before this module runs.
//
export function describe() {
  return "a hoisted function of values.js"
}

console.log(`values.js: reader.js now reads count as ${readCountLater()}`)
