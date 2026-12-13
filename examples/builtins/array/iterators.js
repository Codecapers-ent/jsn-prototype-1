//
// keys, values, entries and Symbol.iterator iterate an array by index, so they visit holes as
// undefined and see elements added while the loop runs.
//

const letters = ["a", , "c"]
console.log([...letters.keys()].join(","))
console.log(JSON.stringify([...letters.values()]))
console.log(JSON.stringify([...letters.entries()]))
console.log(Array.prototype[Symbol.iterator] === Array.prototype.values)

const iterator = ["x", "y"][Symbol.iterator]()
console.log(
  JSON.stringify(iterator.next()),
  JSON.stringify(iterator.next()),
  JSON.stringify(iterator.next()),
)
console.log(iterator[Symbol.iterator]() === iterator)

const growing = [1]
for (const value of growing) {
  if (value < 4) {
    growing.push(value + 1)
  }
}
console.log(growing.join(","))

for (const [index, value] of ["p", "q"].entries()) {
  console.log(index, value)
}
