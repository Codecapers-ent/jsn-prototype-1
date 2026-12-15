// Live bindings
//
// An imported binding follows the exporting module's later assignments, and cannot be assigned
// by the importer.
//

import { count, increment } from "./counter.js"

console.log(count)
increment()
increment()
console.log(count)
try {
  count = 10
} catch (error) {
  console.log(error.constructor.name)
}
