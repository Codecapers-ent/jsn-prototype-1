//
// Arrays may have holes. Setting length cuts or extends the array, writing past the end extends it,
// and each method treats holes in its own way: forEach and map skip them, while join and for-of
// see undefined.
//

const array = [1, 2, 3]
array[6] = 7
console.log(array.length, 4 in array, array[4])
console.log(array.join("."))

const visited = []
array.forEach((value, index) => visited.push(index))
console.log(visited.join(","))
console.log(JSON.stringify(array.map((value) => value * 2)))
console.log(array.filter(() => true).length)
console.log([...array].length, Object.keys(array).join(","))

array.length = 2
console.log(array.length, array.join(","), 2 in array)
array.length = 4
console.log(array.length, JSON.stringify(array))

const counted = []
counted[2] = "c"
console.log(
  counted.length,
  counted.indexOf(undefined),
  counted.findIndex((value) => value === undefined),
)

const big = []
big[4294967294] = "last"
console.log(big.length)
big[4294967295] = "not an index"
console.log(big.length, Object.keys(big).length)
try {
  big.length = 4294967296
} catch (error) {
  console.log(error.constructor.name)
}

delete array[0]
console.log(array.length, 0 in array)
console.log(Array.prototype.concat.call([], [, 1]).length)
