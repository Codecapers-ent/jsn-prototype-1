// Iterates arrays, strings, maps, sets, entries and arguments with for-of.
for (const fruit of ["apple", "banana", "cherry"]) {
  console.log(fruit)
}

for (const [index, letter] of ["x", "y"].entries()) {
  console.log(index, letter)
}

let characters = ""
for (const character of "héllo \u{1F30D}") {
  characters += `[${character}]`
}
console.log(characters)

const capitals = new Map([["France", "Paris"], ["Japan", "Tokyo"]])
for (const [country, capital] of capitals) {
  console.log(`${capital} is the capital of ${country}`)
}

for (const value of new Set([1, 1, 2, 3])) {
  console.log("set value", value)
}

function sumArguments() {
  let sum = 0
  for (const value of arguments) {
    sum += value
  }
  return sum
}
console.log("sum of arguments:", sumArguments(1, 2, 3, 4))

const growing = [1, 2, 3]
for (const value of growing) {
  if (value < 3) {
    growing.push(value * 10)
  }
}
console.log("the loop sees items added during it:", growing.join(","))

let target
const holder = {}
for (holder.value of ["a", "b"]) {
  target = holder.value
}
console.log("assigning to a property each time:", target)

try {
  for (const value of { not: "iterable" }) {
    console.log(value)
  }
} catch (error) {
  console.log("a plain object is not iterable:", error.name)
}
