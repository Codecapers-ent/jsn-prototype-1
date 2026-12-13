//
// Throws an error from a timer callback that no code catches. The program ends with exit code 1
// at the throw, so the timers due after it never run.
//

setTimeout(() => {
  console.log("first timer runs")
}, 10)
setTimeout(() => {
  console.log("second timer throws")
  throw new Error("uncaught in a timer")
}, 30)
setTimeout(() => {
  console.log("third timer never runs")
}, 100)
console.log("timers set")
