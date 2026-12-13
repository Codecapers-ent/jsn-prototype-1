// Evaluates expressions whose meaning depends on precedence, associativity and evaluation order.
console.log(1 + 2 * 3 - 4 / 2)
console.log(2 ** 2 ** 3, (2 ** 2) ** 3)
console.log(10 - 4 - 3, 64 / 4 / 2)
console.log(1 < 2 < 3, 3 > 2 > 1)
console.log(true || false && false, (true || false) && false)
console.log(1 + "2" * 3, "3" - 1 + "1")
console.log(-(2 ** 2), (-2) ** 2)
console.log(!"" + 1, typeof !0)
console.log(1 | 2 & 3 ^ 4, 8 >> 1 + 1)

const order = []
function track(label, value) {
  order.push(label)
  return value
}
track("a", 1) + track("b", 2) * track("c", 3)
console.log("left to right:", order.join(""))

order.length = 0
const object = {}
track("target", object)[track("key", "property")] = track("value", 5)
console.log("assignment order:", order.join(" "))

let value = 1
value += value++ + ++value
console.log("compound with increments:", value)

const list = [1, 2, 3]
let position = 0
list[position++] = list[position] * 10
console.log(list)
