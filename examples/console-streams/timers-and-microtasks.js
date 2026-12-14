//
// Output from synchronous code, promise reactions, queueMicrotask and timers, written to both
// streams. The synchronous lines come first, then every microtask, then the timers in the order
// of their delays. The delays are 1.5 s apart, so the order holds even when a busy machine stalls
// the program between the two setTimeout calls.
//

console.log("sync: start")
setTimeout(() => {
  console.error("timer 1500: error")
  console.log("timer 1500: log")
}, 1500)
setTimeout(() => {
  console.warn("timer 0: warn")
  Promise.resolve().then(() => console.error("timer 0: microtask error"))
  console.log("timer 0: log")
}, 0)
Promise.resolve().then(() => {
  console.error("microtask 1: error")
  queueMicrotask(() => console.log("microtask 3: log, queued by microtask 1"))
})
queueMicrotask(() => console.warn("microtask 2: warn"))
;(async () => {
  console.log("async function: before await")
  await null
  console.error("async function: after await")
})()
console.error("sync: end")
