// Behaviour: process.nextTick ordering
//
// nextTick callbacks run before promise jobs, which run before timers.
//

setTimeout(() => console.log("timeout"), 0)
Promise.resolve().then(() => console.log("promise"))
process.nextTick(() => console.log("nextTick"))
console.log("sync")
