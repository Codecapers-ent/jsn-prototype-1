// Top-level await
//
// A module that awaits at its top level finishes before the modules that import it run.
//

import { value } from "./slow.js"

console.log("main sees", value)
