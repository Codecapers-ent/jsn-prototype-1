//
// Rejects a promise that no code ever handles. The program prints what runs before the microtask
// queue empties, then ends with exit code 1 at the unhandled rejection, before the pending timer
// runs.
//

console.log("before the rejection")
setTimeout(() => {
  console.log("this timer never runs, because the program ends first")
}, 50)
Promise.reject(new Error("nobody handles this"))
Promise.resolve().then(() => {
  console.log("microtasks queued before the end still run")
})
console.log("after the rejection, the synchronous code goes on")
