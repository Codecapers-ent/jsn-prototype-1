//
// Array.fromAsync collects an async iterable, a sync iterable of promises or an array-like object
// into an array, awaiting each element, and returns a promise.
//

async function* produce() {
  yield 1
  await null
  yield 2
  yield 3
}

const fromAsyncIterable = await Array.fromAsync(produce())
console.log(fromAsyncIterable.join(","))

const fromPromises = await Array.fromAsync([Promise.resolve("a"), "b", Promise.resolve("c")])
console.log(fromPromises.join(","))

const mapped = await Array.fromAsync(produce(), async (value) => value * 10)
console.log(mapped.join(","))

const fromArrayLike = await Array.fromAsync({ length: 2, 0: Promise.resolve(5), 1: 6 })
console.log(fromArrayLike.join(","))

try {
  await Array.fromAsync([Promise.reject(new Error("failed element"))])
} catch (error) {
  console.log(error.message)
}
console.log(Array.fromAsync([]) instanceof Promise)

// With another constructor as `this`, fromAsync makes an instance of it.
class Collected {
  constructor() {
    this.kind = "collected"
  }
}
const collected = await Array.fromAsync.call(Collected, ["x", "y"])
console.log(collected.kind, collected.length, collected[1], collected instanceof Collected)

// A map function that throws closes the iterator it was reading.
const closing = {
  [Symbol.iterator]() {
    let count = 0
    return {
      next: () => ({ value: count++, done: false }),
      return() {
        console.log("closed after", count)
        return {}
      },
    }
  },
}
try {
  await Array.fromAsync(closing, (value) => {
    if (value === 2) {
      throw new Error("map failed")
    }
    return value
  })
} catch (error) {
  console.log(error.message)
}
