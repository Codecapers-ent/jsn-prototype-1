//
// Function.prototype.call, apply and bind set this and the arguments of a call. A bound function
// keeps its bound this, even when called with call, and prepends its bound arguments.
//

function describe(greeting, punctuation) {
  return greeting + ", " + this.name + punctuation
}

const ada = { name: "Ada" }
const bob = { name: "Bob" }
console.log(describe.call(ada, "Hello", "!"))
console.log(describe.apply(bob, ["Hi", "?"]))
console.log(describe.apply(ada, { length: 2, 0: "Hey", 1: "." }))

const boundToAda = describe.bind(ada, "Welcome")
console.log(boundToAda("!"))
console.log(boundToAda.call(bob, "?"))
console.log(boundToAda.name, boundToAda.length, describe.length)

const twiceBound = boundToAda.bind(bob, ";")
console.log(twiceBound(), twiceBound.name, twiceBound.length)

function whatIsThis() {
  return this
}
console.log(whatIsThis.call(undefined), whatIsThis.call(null), typeof whatIsThis.call(5))

function Point(x, y) {
  this.x = x
  this.y = y
}
const PointOnLine = Point.bind(null, 10)
const point = new PointOnLine(20)
console.log(point.x, point.y, point instanceof Point, point instanceof PointOnLine)
console.log("prototype" in PointOnLine)

console.log(Math.max.apply(null, [3, 9, 4]))
console.log(Array.prototype.slice.call("abc").join("|"))
console.log([].concat.call([1], [2], 3).join(","))
