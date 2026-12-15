// The temporal dead zone across a cycle
//
// Reading an imported let binding before its module has run throws a ReferenceError.
//

import "./first.js"

console.log("done")
