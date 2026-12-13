//
// Function.prototype.caller and Function.prototype.arguments are accessors whose getter and setter
// are both the %ThrowTypeError% function, so reading or writing them on a strict function throws a
// TypeError. Strict functions, arrow functions and class methods have no own caller or arguments.
//

"use strict"

const callerDescriptor = Object.getOwnPropertyDescriptor(Function.prototype, "caller")
const argumentsDescriptor = Object.getOwnPropertyDescriptor(Function.prototype, "arguments")
console.log(typeof callerDescriptor.get, callerDescriptor.get === callerDescriptor.set)
console.log(callerDescriptor.get === argumentsDescriptor.get)
console.log(argumentsDescriptor.get === argumentsDescriptor.set)
console.log(callerDescriptor.enumerable, callerDescriptor.configurable)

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
