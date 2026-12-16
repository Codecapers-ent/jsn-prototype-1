//
// process.nextTick: callbacks run before promise jobs, a tick queued by a tick runs in the same
// turn, and a tick queued by a promise job runs once the microtasks are done, as in node.
//

process.nextTick((a, b) => console.log("tick with", a, b), 1, "two")
Promise.resolve().then(() => console.log("promise"))
console.log("sync")

setTimeout(() => {
  Promise.resolve().then(() => {
    console.log("p1")
    process.nextTick(() => console.log("tick from a promise"))
    Promise.resolve().then(() => console.log("p2"))
  })
  process.nextTick(() => {
    console.log("t1")
    Promise.resolve().then(() => console.log("promise from a tick"))
    process.nextTick(() => console.log("t2"))
  })
  console.log("timer")
}, 0)

setTimeout(() => {
  setImmediate(() => {
    console.log("immediate")
    process.nextTick(() => console.log("tick after the immediate"))
  })
  setTimeout(() => console.log("next timer"), 0)
}, 5)

try {
  process.nextTick("not a function")
} catch (error) {
  console.log(error.code, error.message)
}
