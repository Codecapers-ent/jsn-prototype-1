//
// Awaits at the top level of the entry module a promise that never settles. Timers set before the
// await still run, and once nothing is left to run the module is still waiting, so the program
// ends with exit code 13 and a warning on standard error, and the line after the await never
// prints.
//

console.log("before the await")

setTimeout(() => {
  console.log("a timer set before the await still runs")
}, 10)

await new Promise(() => {})

console.log("never printed")
