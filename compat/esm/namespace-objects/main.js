// Namespace objects
//
// A namespace import is a sealed, null-prototype object with a Module tag and the exports as
// sorted keys.
//

import * as ns from "./lib.js"

console.log(Object.keys(ns).join(","))
console.log(Object.prototype.toString.call(ns), Object.getPrototypeOf(ns) === null)
console.log(Object.isSealed(ns), Object.isFrozen(ns), Reflect.set(ns, "b", 1))
try {
  ns.b = 1
} catch (error) {
  console.log(error instanceof TypeError)
}
console.log(Object.getOwnPropertyDescriptor(ns, "a").writable, "c" in ns)
