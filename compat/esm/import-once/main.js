// One instance per module
//
// Two specifiers that resolve to the same file give the same module, which runs once.
//

import { id } from "./lib.js"
import { id as sameId } from "./folder/../lib.js"

console.log(id === sameId)
