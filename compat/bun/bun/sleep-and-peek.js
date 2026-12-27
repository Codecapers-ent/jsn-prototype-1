// Behaviour: Bun.sleep, Bun.sleepSync, Bun.peek and Bun.nanoseconds
//
// Waits, and reads a promise's state without waiting.
//

const start = Bun.nanoseconds()
await Bun.sleep(5)
Bun.sleepSync(5)
console.log(Bun.nanoseconds() - start >= 9e6)
const pending = new Promise(() => {})
const rejected = Promise.reject(new Error("no"))
rejected.catch(() => {})
console.log(Bun.peek(Promise.resolve(1)), Bun.peek(pending) === pending, Bun.peek(rejected).message,
  Bun.peek(2))
console.log(Bun.peek.status(Promise.resolve(1)), Bun.peek.status(pending), Bun.peek.status(rejected))
