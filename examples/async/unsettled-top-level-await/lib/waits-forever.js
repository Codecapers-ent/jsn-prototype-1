//
// Awaits at the top level a promise whose resolve function is never called, so the module never
// finishes running and a module that imports it never starts.
//

console.log("waits-forever.js starts")

export let ready = false

await new Promise((resolve) => {
  console.log(`the executor ran, and resolve is a ${typeof resolve} that nobody calls`)
})

ready = true
console.log("never printed")
