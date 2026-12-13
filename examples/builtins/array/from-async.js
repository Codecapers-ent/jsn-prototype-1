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
