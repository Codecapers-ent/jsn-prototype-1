//
// Throws an error inside a queueMicrotask callback that nothing catches. The error ends the
// program with exit code 1 and its stack on standard error, so the timer queued before it never
// prints and neither does the microtask queued after it.
//

setTimeout(() => console.log("timer: not reached"), 0)
console.log("before the microtask")
queueMicrotask(() => {
  console.log("in the microtask, about to throw")
  throw new Error("thrown in a microtask")
})
queueMicrotask(() => console.log("second microtask: not reached"))
console.log("end of the module body")
