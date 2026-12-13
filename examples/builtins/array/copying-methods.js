//
// The ES2023 copying methods toSorted, toReversed, toSpliced and with return a new array and leave
// the original as it was. They turn holes into undefined.
//

const original = [3, 1, 2]
const sorted = original.toSorted()
const reversed = original.toReversed()
const spliced = original.toSpliced(1, 1, "a", "b")
const replaced = original.with(-1, 99)
console.log(original.join(","))
console.log(sorted.join(","), reversed.join(","), spliced.join(","), replaced.join(","))
console.log(original.toSorted((a, b) => b - a).join(","))
console.log(original.toSpliced(1).join(","), original.toSpliced().length)

const holes = [1, , 3]
console.log(1 in holes, 1 in holes.toReversed(), holes.toReversed()[1])

try {
  original.with(3, 0)
} catch (error) {
  console.log(error.constructor.name)
}
try {
  original.with(-4, 0)
} catch (error) {
  console.log(error.constructor.name)
}
console.log(Array.prototype.with.call({ length: 2, 0: "a", 1: "b" }, 0, "z").join(","))
