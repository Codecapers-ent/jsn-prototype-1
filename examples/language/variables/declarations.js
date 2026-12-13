// Declares variables with var, let and const and shows which can change.
var counter = 1
let total = 10
const limit = 100
counter = counter + 1
total += counter
console.log(counter, total, limit)

try {
  limit = 200
} catch (error) {
  console.log("assigning to a const throws", error.name)
}
console.log("limit is still", limit)

const settings = { theme: "dark" }
settings.theme = "light"
settings.fontSize = 14
console.log("a const object can still change inside:", settings.theme, settings.fontSize)

let first = 1, second = 2, third
console.log(first, second, third)

let unassigned
console.log("a let without a value is", unassigned)

var redeclared = "one"
var redeclared = "two"
console.log("var can be declared twice:", redeclared)

let chained
let other
chained = other = 5
console.log("chained assignment:", chained, other)
