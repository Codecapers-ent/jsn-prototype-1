//
// Atomics.waitAsync returns { async, value }. When the value differs or the timeout is 0 the
// result is ready at once (async false, value a string); otherwise value is a promise that
// Atomics.notify settles with "ok".
//

const array = new Int32Array(new SharedArrayBuffer(8))
array[0] = 7

const notEqual = Atomics.waitAsync(array, 0, 1)
console.log(notEqual.async, notEqual.value, Object.keys(notEqual).join(","))

const noWait = Atomics.waitAsync(array, 0, 7, 0)
console.log(noWait.async, noWait.value)

const waiting = Atomics.waitAsync(array, 0, 7)
console.log(waiting.async, waiting.value instanceof Promise)
console.log(Atomics.notify(array, 0, 1))
console.log(await waiting.value)

try {
  Atomics.waitAsync(new Int32Array(4), 0, 0)
} catch (error) {
  console.log(error.constructor.name)
}
