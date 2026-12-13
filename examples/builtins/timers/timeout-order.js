//
// setTimeout callbacks run after the synchronous code and its microtasks, earliest due time first,
// and in the order they were set when their delays are equal. The microtasks a callback queues
// run before the next callback. A timer set inside a callback is due later than every timer set
// at the start, however late that callback runs.
//

setTimeout(() => console.log("300 ms"), 300)
setTimeout(() => console.log("10 ms, first"), 10)
setTimeout(() => console.log("10 ms, second"), 10)
setTimeout(() => {
  console.log("100 ms")
  Promise.resolve().then(() => console.log("microtask from the 100 ms callback"))
  setTimeout(() => console.log("set at 100 ms for 300 ms more"), 300)
}, 100)
setTimeout((first, second) => console.log("arguments: " + first + " " + second), 200, "a", "b")
Promise.resolve().then(() => console.log("microtask before any timer"))
console.log("synchronous code")
