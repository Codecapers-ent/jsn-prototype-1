//
// Function.prototype.caller and Function.prototype.arguments are accessors. In node 26 each has its
// own getter and setter (named "get caller", "set caller" and so on), and reading or writing them
// on a strict function throws a TypeError. Strict functions, arrow functions and class methods have
// no own caller or arguments.
//

"use strict"

const callerDescriptor = Object.getOwnPropertyDescriptor(Function.prototype, "caller")
const argumentsDescriptor = Object.getOwnPropertyDescriptor(Function.prototype, "arguments")
console.log(typeof callerDescriptor.get, callerDescriptor.get === callerDescriptor.set)
console.log(callerDescriptor.get === argumentsDescriptor.get)
console.log(argumentsDescriptor.get === argumentsDescriptor.set)
console.log(callerDescriptor.enumerable, callerDescriptor.configurable)
console.log(callerDescriptor.get.name, callerDescriptor.set.name, argumentsDescriptor.get.name, argumentsDescriptor.set.name)
console.log(callerDescriptor.get.length, callerDescriptor.set.length)

const thrower = callerDescriptor.get
console.log(thrower.length, Object.isFrozen(thrower), Object.isExtensible(thrower))

function strictFunction() {}
const arrow = () => {}
class Shape {
  method() {}
}
for (const fn of [strictFunction, arrow, Shape.prototype.method]) {
  console.log(Object.hasOwn(fn, "caller"), Object.hasOwn(fn, "arguments"))
}

for (const read of [() => strictFunction.caller, () => strictFunction.arguments, () => arrow.caller]) {
  try {
    read()
  } catch (error) {
    console.log(error.constructor.name)
  }
}
try {
  strictFunction.caller = null
} catch (error) {
  console.log(error.constructor.name)
}
try {
  thrower()
} catch (error) {
  console.log(error.constructor.name)
}
