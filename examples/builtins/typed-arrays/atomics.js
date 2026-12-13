//
// Atomics on a typed array over a non-shared ArrayBuffer: every read-modify-write function returns
// the old value, and wait refuses a non-shared buffer.
//

const array = new Int32Array(4)
console.log(Atomics.store(array, 0, 5), Atomics.load(array, 0))
console.log(Atomics.add(array, 0, 3), array[0])
console.log(Atomics.sub(array, 0, 1), array[0])
console.log(Atomics.and(array, 0, 0b110), array[0])
console.log(Atomics.or(array, 0, 0b1001), array[0])
console.log(Atomics.xor(array, 0, 0b1111), array[0])
console.log(Atomics.exchange(array, 0, 100), array[0])
console.log(Atomics.compareExchange(array, 0, 100, 200), array[0])
console.log(Atomics.compareExchange(array, 0, 999, 300), array[0])
console.log(Atomics.isLockFree(4), Atomics.notify(array, 0, 1))

const small = new Uint8Array(1)
console.log(Atomics.add(small, 0, 300), small[0], Atomics.sub(small, 0, 50), small[0])
const big = new BigInt64Array(1)
console.log(Atomics.add(big, 0, 5n), Atomics.load(big, 0))

for (const action of [
  () => Atomics.wait(array, 0, 0),
  () => Atomics.load(new Float64Array(1), 0),
  () => Atomics.load(array, 4),
]) {
  try {
    action()
  } catch (error) {
    console.log(error.constructor.name)
  }
}
console.log(Object.prototype.toString.call(Atomics))
