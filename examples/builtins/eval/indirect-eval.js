//
// An indirect call to eval, any call that is not written eval(...), runs code in the global scope,
// in sloppy mode unless the code itself starts with "use strict". Its var and function
// declarations become properties of the global object.
//

const local = "module variable"
const indirect = eval
globalThis.globalValue = "global value"

console.log(indirect("typeof local"), (0, eval)("globalValue"))
indirect("var createdGlobally = 'on the global object'")
console.log(globalThis.createdGlobally, createdGlobally)
indirect("function globalFunction() { return 'global function' }")
console.log(globalThis.globalFunction())

console.log(
  indirect("this === globalThis"),
  indirect("(function () { return this })() === globalThis"),
)
console.log(indirect("'use strict'; (function () { return this })()"))
console.log(indirect("x = 5; x"), globalThis.x)
try {
  indirect("'use strict'; undeclaredStrict = 1")
} catch (error) {
  console.log(error.constructor.name)
}
console.log(indirect("with ({ inWith: 'with works in sloppy code' }) inWith"))
console.log(globalThis.eval === eval, typeof eval, eval.name, eval.length)
