// Shows edge cases of the `extends` clause: extending null, extending a value that is not a
// constructor, and that the heritage expression runs exactly once.
class FromNull extends null {}
console.log("prototype of FromNull.prototype is null:", Object.getPrototypeOf(FromNull.prototype) === null)
console.log("FromNull inherits from Function.prototype:", Object.getPrototypeOf(FromNull) === Function.prototype)
try {
  new FromNull()
  console.log("constructed")
} catch (error) {
  console.log("new FromNull():", error.name)
}

// A constructor that returns an object works even though there is no parent to call.
class FromNullReturning extends null {
  constructor() {
    return Object.create(FromNullReturning.prototype)
  }
}
const made = new FromNullReturning()
console.log("returned object is instance:", made instanceof FromNullReturning)
console.log("has no Object.prototype methods:", typeof made.toString)

function tryExtends(label, makeParent) {
  try {
    const parent = makeParent()
    class Sub extends parent {}
    console.log(`${label}: defined`, typeof Sub)
  } catch (error) {
    console.log(`${label}:`, error.name)
  }
}
tryExtends("extends 42", () => 42)
tryExtends("extends a string", () => "text")
tryExtends("extends undefined", () => undefined)
tryExtends("extends an arrow function", () => () => {})
tryExtends("extends a method", () => ({ method() {} }).method)
tryExtends("extends a generator function", () => function* () {})
tryExtends("extends a plain function", () => function () {})

// A constructor whose prototype property is not an object or null is rejected.
function BadPrototype() {}
BadPrototype.prototype = 3
tryExtends("extends a function with prototype 3", () => BadPrototype)

// The heritage expression is evaluated once, when the class is defined.
let evaluations = 0
function pickParent() {
  evaluations++
  return class Picked {
    hello() {
      return "hello from Picked"
    }
  }
}
class Chosen extends pickParent() {}
console.log("evaluations after definition:", evaluations)
new Chosen()
new Chosen()
console.log("evaluations after two instances:", evaluations, new Chosen().hello())

// A class defined in a loop evaluates its heritage once per definition.
const parents = [class A {}, class B {}, class C {}]
let index = 0
const names = []
for (let round = 0; round < 3; round++) {
  const Made = class extends parents[index++] {}
  names.push(Object.getPrototypeOf(Made).name)
}
console.log("parents per definition:", names.join(" "), "index:", index)

// The heritage expression is evaluated before the class name is bound, so it cannot see it.
try {
  class SelfReference extends SelfReference {}
  console.log("defined", typeof SelfReference)
} catch (error) {
  console.log("extends itself:", error.name)
}
