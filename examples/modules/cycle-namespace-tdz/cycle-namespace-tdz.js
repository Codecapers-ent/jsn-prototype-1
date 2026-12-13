//
// The namespace object of a module that has not run yet, read from inside a cycle of imports. This
// module imports the namespace of values.js first, and values.js imports reader.js, which imports
// the namespace of values.js back. So reader.js runs first, while the let binding of values.js is
// uninitialized, and prints what its namespace object does then. Once both have run, this module
// reads the same namespace and every export has its value.
//

import * as values from "./lib/values.js"
import { readerNamespace, readCountLater } from "./lib/reader.js"

console.log("cycle-namespace-tdz.js runs last")
console.log(`reader.js saw the same namespace object: ${readerNamespace === values}`)
console.log(`values.count now: ${values.count}`)
console.log(`Object.keys(values) now: ${JSON.stringify(Object.keys(values))}`)
console.log(`readCountLater() from reader.js: ${readCountLater()}`)
