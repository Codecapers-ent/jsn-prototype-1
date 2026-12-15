// Import cycles
//
// Two modules that import each other can call each other's hoisted functions.
//

import { isEven } from "./even.js"

console.log(isEven(10), isEven(7))
