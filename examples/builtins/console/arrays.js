//
// console.log with arrays: holes print as empty items, arrays over 100 items stop with a count of
// the rest, long arrays of numbers line up in columns, and extra properties print after the items.
//

console.log([])
console.log([1, "two", [3, [4, [5, [6]]]], null, undefined])
console.log([1, , 3], [, , ,], new Array(5), [1, , , , 5])
const withProperties = [1, 2]
withProperties.label = "extra"
withProperties[-1] = "negative"
console.log(withProperties)
console.log(Array.from({ length: 26 }, (_, index) => index))
console.log(Array.from({ length: 101 }, (_, index) => index))
console.log(Array.from({ length: 150 }, (_, index) => index * 3))
console.log(Array.from({ length: 30 }, (_, index) => "item" + index))
console.log(Array.from({ length: 8 }, (_, index) => "a".repeat(index + 1)))
console.log(Array.from({ length: 12 }, (_, index) => ({ id: index })))
console.log(
  [
    ["nested", "rows"],
    ["of", "strings"],
  ],
  [
    [1, 2, 3],
    [4, 5, 6],
    [7, 8, 9],
  ],
)
console.log([
  "a long string that takes up a good part of the line",
  "and another one beside it",
  "third",
])
console.log([-0, 0, NaN, 1n, Symbol("s"), true])
console.log(Object.assign([1], { length: 3 }))
