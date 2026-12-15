// Imports are hoisted
//
// An imported function can be called above the import declaration that brings it in.
//

console.log(helper())

import { helper } from "./lib.js"
