//
// Promise.withResolvers returns a promise with its resolve and reject functions, so code outside
// an executor can settle it. A promise settles once: later calls are ignored.
//

const { promise, resolve, reject } = Promise.withResolvers()
promise.then((value) => console.log("resolved with " + value))
resolve("first")
resolve("second")
reject(new Error("too late"))

const second = Promise.withResolvers()
second.promise.catch((error) => console.log("rejected with " + error.message))
second.reject(new Error("failure"))

function makeQueue() {
  const waiting = []
  return {
    take() {
      const pending = Promise.withResolvers()
      waiting.push(pending.resolve)
      return pending.promise
    },
    put(value) {
      waiting.shift()(value)
    },
  }
}
const queue = makeQueue()
queue.take().then((value) => console.log("took " + value))
queue.take().then((value) => console.log("took " + value))
queue.put("one")
queue.put("two")

const selfResolved = Promise.withResolvers()
selfResolved.resolve(selfResolved.promise)
selfResolved.promise.catch((error) => console.log("self resolution: " + error.constructor.name))

const executorThrows = new Promise(() => {
  throw new Error("thrown in executor")
})
executorThrows.catch((error) => console.log(error.message))

try {
  new Promise("not a function")
} catch (error) {
  console.log("executor check: " + error.constructor.name)
}
try {
  Promise()
} catch (error) {
  console.log("call without new: " + error.constructor.name)
}
