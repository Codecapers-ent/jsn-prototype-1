//
// Imports from a cycle of two modules and calls functions that go back and forth across it, after
// both modules have run.
//

import { isEven } from "./lib/even.js"
import { isOdd, describeLater } from "./lib/odd.js"

console.log("cycles.js runs last")
console.log(`isEven(10) = ${isEven(10)}, isOdd(7) = ${isOdd(7)}, isEven(3) = ${isEven(3)}`)
console.log(`describeLater() = ${describeLater()}`)
