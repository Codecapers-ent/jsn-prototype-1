//
// Function.prototype.toString returns the exact source text of a function written in the program,
// from its first token to its last, comments and spacing kept.
//

function add(a, b) {
  // Adds two numbers.
  return a + b
}
const arrow = (x) =>   x * 2
class Counter {
  count = 0
  increment() { this.count++ }
}
const object = { method(a) { return a }, get value() { return 1 } }

console.log(add.toString())
console.log(String(arrow))
console.log(Counter.toString())
console.log(object.method.toString())
console.log(Object.getOwnPropertyDescriptor(object, "value").get.toString())
console.log(`${async function named() { await 1 }}`)
console.log((function* generate() { yield 1 }).toString())
