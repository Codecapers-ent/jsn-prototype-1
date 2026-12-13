//
// Awaits a rejected promise at the top level of the entry module. The rejection ends the module's
// evaluation, so the line after the await never prints and the program ends with exit code 1.
//

console.log("before the await")
await new Promise((resolve, reject) => {
  setTimeout(() => {
    reject(new Error("the awaited promise rejected"))
  }, 10)
})
console.log("never printed")
