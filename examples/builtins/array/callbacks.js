//
// The callback methods of Array.prototype: map, filter, forEach, some, every, find, findIndex,
// findLast and findLastIndex. Each callback gets the element, its index and the array, and an
// optional second argument sets this inside the callback.
//

const numbers = [5, 12, 8, 130, 44]

console.log(numbers.map((value, index) => value * index).join(","))
console.log(numbers.filter((value) => value > 10).join(","))
numbers.forEach((value, index, array) => {
  if (index === 0) {
    console.log("forEach sees the same array: " + (array === numbers))
  }
})
console.log(
  numbers.some((value) => value > 100),
  numbers.some((value) => value > 1000),
)
console.log(
  numbers.every((value) => value > 1),
  numbers.every((value) => value > 5),
)
console.log(
  numbers.find((value) => value > 10),
  numbers.find((value) => value > 1000),
)
console.log(
  numbers.findIndex((value) => value > 10),
  numbers.findIndex((value) => value > 1000),
)
console.log(
  numbers.findLast((value) => value > 10),
  numbers.findLastIndex((value) => value > 10),
)
console.log(
  numbers.findLast((value) => value < 0),
  numbers.findLastIndex((value) => value < 0),
)
console.log(
  [].some(() => true),
  [].every(() => false),
)

const limits = { minimum: 10 }
console.log(
  numbers
    .filter(function (value) {
      return value >= this.minimum
    }, limits)
    .join(","),
)

const visited = []
const growing = [1, 2, 3]
growing.forEach((value) => {
  visited.push(value)
  if (growing.length < 5) {
    growing.push(value * 10)
  }
})
console.log(visited.join(","), growing.join(","))

try {
  numbers.map("not a function")
} catch (error) {
  console.log(error.constructor.name)
}
