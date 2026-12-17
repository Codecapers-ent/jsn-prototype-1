//
// The node:console module: the global console as its default export, and each method,
// the Console class and the inspector methods as named exports.
//

import consoleModule, { Console, log, count } from "node:console"

console.log(consoleModule === console)
console.log(Console === console.Console, log === console.log, count === console.count)
console.log(Object.keys(consoleModule).join(" "))
log("through the named export")
const context = console.context()
context.count("context calls")
context.count("context calls")
console.count("context calls")
console.log(typeof context.log, typeof context.profile, context === console)
