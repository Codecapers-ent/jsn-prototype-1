//
// Waits at a top-level await between two values of its export, so a module that imports it can see
// which one it has.
//

console.log("waits.js starts")

export let stage = "waiting"

await new Promise((resolve) => setTimeout(resolve, 20))
stage = "done"

console.log("waits.js ends")
