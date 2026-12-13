//
// The arguments object holds every argument a non-arrow function received, as an array-like object
// that turns into an array with Array.from or spread. Module code is strict, so it does not track
// the parameters.
//

function inspect(first) {
  console.log(arguments.length, first, arguments[0], arguments[2])
  first = "changed"
  console.log(arguments[0])
  console.log(Array.isArray(arguments), Array.from(arguments).join(","), [...arguments].length)
  return Object.prototype.toString.call(arguments)
}
console.log(inspect("a", "b", "c"))

function sum() {
  let total = 0
  for (const value of arguments) {
    total += value
  }
  return total
}
console.log(sum(1, 2, 3, 4))

function outer() {
  const inner = () => arguments[0]
  return inner("ignored")
}
console.log(outer("from outer"))

function noCallee() {
  try {
    return arguments.callee
  } catch (error) {
    return error.constructor.name
  }
}
console.log(noCallee())

function restAndDefaults(a, b = 2, ...rest) {
  return [a, b, rest.length, arguments.length].join(",")
}
console.log(restAndDefaults(1))
console.log(restAndDefaults(1, undefined, 3, 4))
