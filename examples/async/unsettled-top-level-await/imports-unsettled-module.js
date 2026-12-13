//
// Imports a module whose top-level await never settles. The importing module waits for it, so its
// body never runs, and the program ends with exit code 13 once nothing is left to run.
//

import { ready } from "./lib/waits-forever.js"

console.log(`never printed: ${ready}`)
