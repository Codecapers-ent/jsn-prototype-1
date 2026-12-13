//
// Typed arrays share the Array methods that do not change length, plus set and subarray.
// subarray shares the buffer, while slice copies.
//

const numbers = new Int16Array([5, -3, 8, 1, -7, 2])
console.log(numbers.length, numbers.byteLength, numbers.byteOffset, numbers.buffer.byteLength)
console.log(
  numbers.map((value) => value * 2).join(","),
  numbers.filter((value) => value > 0).join(","),
)
console.log(
  numbers.reduce((sum, value) => sum + value),
  numbers.indexOf(8),
  numbers.includes(-7),
  numbers.at(-1),
)
console.log(
  numbers.find((value) => value < 0),
  numbers.findLastIndex((value) => value < 0),
  numbers.some((value) => value > 7),
  numbers.every((value) => value > -8),
)
console.log(numbers.join("|"), numbers.toString(), String(new Uint8Array(0)))

const sortedCopy = numbers.toSorted()
console.log(sortedCopy.join(","), numbers.join(","), sortedCopy instanceof Int16Array)
numbers.sort()
console.log(numbers.join(","))
numbers.sort((a, b) => b - a)
console.log(numbers.join(","))
console.log(
  numbers.toReversed().join(","),
  numbers.with(0, 100).join(","),
  numbers.reverse() === numbers,
)

const view = numbers.subarray(1, 4)
view[0] = 99
console.log(view.join(","), numbers.join(","), view.byteOffset, view.buffer === numbers.buffer)
const copy = numbers.slice(1, 4)
copy[0] = -99
console.log(copy.join(","), numbers[1], copy.buffer === numbers.buffer)

const target = new Uint8Array(6)
target.set([1, 2, 3])
target.set(new Uint8Array([9, 9]), 4)
console.log(target.join(","))
try {
  target.set([1, 2, 3], 5)
} catch (error) {
  console.log(error.constructor.name)
}
target.copyWithin(0, 4)
target.fill(7, 2, 4)
console.log(target.join(","), [...target.keys()].length, [...target.entries()][1].join(":"))

console.log(
  Uint8Array.of(1, 2, 300).join(","),
  Float64Array.from({ length: 3 }, (_, index) => index / 2).join(","),
)
const overlap = new Uint8Array([1, 2, 3, 4, 5, 6])
overlap.set(overlap.subarray(0, 4), 2)
console.log(overlap.join(","))
console.log(
  new Uint8Array(new Uint16Array([258, 3])).join(","),
  new Uint16Array(new Uint8Array([1, 2]).buffer).length,
)
try {
  new Uint16Array(new ArrayBuffer(3))
} catch (error) {
  console.log(error.constructor.name)
}
try {
  new Uint32Array(new ArrayBuffer(8), 1)
} catch (error) {
  console.log(error.constructor.name)
}
