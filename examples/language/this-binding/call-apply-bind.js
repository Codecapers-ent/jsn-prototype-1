// Sets this explicitly with call, apply and bind, and partially applies arguments with bind.
function introduce(greeting, punctuation) {
  return `${greeting}, I am ${this.name}${punctuation}`
}
const alice = { name: "Alice" }
const bob = { name: "Bob" }
console.log(introduce.call(alice, "Hi", "!"))
console.log(introduce.apply(bob, ["Hello", "."]))

const aliceIntroduces = introduce.bind(alice)
console.log(aliceIntroduces("Hey", "?"))
const aliceSaysHowdy = introduce.bind(alice, "Howdy")
console.log(aliceSaysHowdy("!!"))
console.log("bind again does not change this:", aliceIntroduces.bind(bob)("Yo", "~"))
console.log("call cannot override a bound this:", aliceIntroduces.call(bob, "Hey", "."))

function multiply(left, right) {
  return left * right
}
const double = multiply.bind(null, 2)
const triple = multiply.bind(undefined, 3)
console.log(double(21), triple(5), double.length, double.name)

function readThis() {
  return this
}
console.log("primitives are not boxed in strict code:", typeof readThis.call(5), readThis.call(null))

console.log("max with apply:", Math.max.apply(null, [3, 99, 7]))

function Point(x, y) {
  this.x = x
  this.y = y
}
const BoundPoint = Point.bind(null, 10)
const point = new BoundPoint(20)
console.log("new ignores the bound this:", point.x, point.y, point instanceof Point)

class Logger {
  constructor(prefix) {
    this.prefix = prefix
    this.log = this.log.bind(this)
  }
  log(message) {
    return `${this.prefix} ${message}`
  }
}
const { log } = new Logger("[app]")
console.log(["start", "stop"].map(log).join(" | "))

const borrowed = Array.prototype.slice.call("abc", 1)
console.log("borrowing a method:", borrowed)
