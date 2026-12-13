//
// Throws an error at the top level of the entry module after setting a timer. The program ends
// with exit code 1 at the throw, so the timer never runs.
//

setTimeout(() => {
  console.log("this timer never runs")
}, 0)
console.log("about to throw")
throw new TypeError("thrown at the top level")
