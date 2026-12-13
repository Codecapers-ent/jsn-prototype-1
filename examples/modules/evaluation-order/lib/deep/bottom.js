//
// Sits in a nested folder and imports shared.js with a ../ path and a ./../ path, which both name
// the module that has already run.
//

import { record } from "../shared.js"
import { record as sameRecord } from "./../shared.js"

console.log(`deep/bottom.js runs, same function either way: ${record === sameRecord}`)
console.log(`deep/bottom.js: record() = ${record()}`)
