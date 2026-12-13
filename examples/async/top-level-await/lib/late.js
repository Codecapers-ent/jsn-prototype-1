//
// Is loaded only by the dynamic import in entry.js, and awaits at its top level, so the import()
// promise resolves only once this module has finished.
//

console.log("late: starts when entry.js imports it")
await new Promise((resolve) => {
  setTimeout(resolve, 10)
})
console.log("late: finished its own await")

//
// The value entry.js prints from the namespace that import() resolves to.
//
export const message = "a message from late.js"
