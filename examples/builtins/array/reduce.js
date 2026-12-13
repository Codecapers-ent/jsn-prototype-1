//
// Array.prototype.reduce and reduceRight fold an array into one value, from the left and from the
// right, with or without an initial value.
//

const values = [1, 2, 3, 4]
console.log(values.reduce((sum, value) => sum + value))
console.log(values.reduce((sum, value) => sum + value, 100))
console.log(values.reduceRight((text, value) => text + value, ""))
console.log(["a", "b", "c"].reduceRight((text, value) => text + value))

const calls = []
values.reduce((accumulator, value, index, array) => {
  calls.push(`${accumulator}+${value}@${index}/${array.length}`)
  return accumulator + value
})
console.log(calls.join(" "))

const counts = "mississippi".split("").reduce((tally, letter) => {
  tally[letter] = (tally[letter] ?? 0) + 1
  return tally
}, {})
console.log(JSON.stringify(counts))

console.log([42].reduce(() => "never called"))
console.log([].reduce((a, b) => a + b, "initial"))
try {
  ;[].reduce((a, b) => a + b)
} catch (error) {
  console.log(error.constructor.name)
}
try {
  ;[].reduceRight((a, b) => a + b)
} catch (error) {
  console.log(error.constructor.name)
}

const nested = [
  [0, 1],
  [2, 3],
  [4, 5],
].reduceRight((flat, pair) => flat.concat(pair), [])
console.log(nested.join(","))
