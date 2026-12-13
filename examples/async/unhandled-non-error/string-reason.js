//
// Rejects a promise with a string, not an Error, and never handles it. The program prints what
// runs before the microtask queue empties, then ends with exit code 1, and node's message on
// standard error names the string as the reason. The pending timer never runs.
//

console.log("before the rejection")
setTimeout(() => {
  console.log("this timer never runs, because the program ends first")
}, 0)
Promise.reject("a plain string reason")
Promise.resolve().then(() => {
  console.log("a microtask queued before the end still runs")
})
