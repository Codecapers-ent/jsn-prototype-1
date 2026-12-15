//
// Writes to standard output from the entry module, from a promise reaction and from a timer,
// with a line on standard error after each. When every write to standard output fails, node
// queues an 'error' event for the failed writes before its next tick: the first one is ignored,
// and the next one ends the program with exit code 1. Writes that fail before the same tick share
// one event, so the order of the module, its microtasks and the timer decides the exit code.
//

console.log("module: first line")
console.log("module: second line")
console.error("module: done")
Promise.resolve().then(() => {
  console.log("microtask: line")
  console.error("microtask: done")
})
setTimeout(() => {
  console.log("timer: line")
  console.error("timer: done")
}, 0)
