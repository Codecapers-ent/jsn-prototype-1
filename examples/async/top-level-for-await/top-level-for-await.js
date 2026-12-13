//
// Imports a module that runs a for await loop at its top level. The importing module waits until
// the loop has ended and the module has finished, so the values it imports are complete when its
// body starts.
//

import { total, values } from "./lib/collect.js"

console.log(`top-level-for-await.js runs after collect.js: values ${values.join(", ")}`)
console.log(`total ${total}`)
