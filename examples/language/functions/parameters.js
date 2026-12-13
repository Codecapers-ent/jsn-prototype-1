// Calls functions with default, rest and missing parameters.
function greet(name = "stranger", greeting = `Hello`) {
  return `${greeting}, ${name}!`
}
console.log(greet())
console.log(greet("Ada"))
console.log(greet("Ada", "Welcome"))
console.log(greet(undefined, "Hi"))
console.log(greet(null))

function sum(...numbers) {
  let total = 0
  for (const number of numbers) {
    total += number
  }
  return total
}
console.log(sum(), sum(1), sum(1, 2, 3, 4))

function describe(first, ...others) {
  return `${first} and ${others.length} others: ${others.join(", ")}`
}
console.log(describe("alpha", "beta", "gamma"))

function showMissing(first, second) {
  return [first, second, typeof second]
}
console.log(showMissing(1))
console.log("extra arguments are ignored:", showMissing(1, 2, 3))

let calls = 0
function nextValue() {
  calls++
  return calls * 100
}
function withComputedDefault(value = nextValue()) {
  return value
}
console.log(withComputedDefault(), withComputedDefault(5), withComputedDefault(), "calls:", calls)

function append(item, list = []) {
  list.push(item)
  return list
}
console.log("a fresh default each call:", append(1), append(2))
