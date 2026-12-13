//
// Boolean.prototype.toString and Boolean.prototype.valueOf work on a boolean primitive and on a
// Boolean wrapper object, and throw a TypeError for any other this value.
//

console.log(true.toString(), false.toString())
console.log(typeof true.valueOf(), false.valueOf())

const wrapped = new Boolean(false)
console.log(typeof wrapped, wrapped.toString(), wrapped.valueOf())
console.log(wrapped ? "wrapper is truthy" : "wrapper is falsy")
console.log(Object(true).valueOf() === true)

console.log(Boolean.prototype.toString.call(true))
console.log(Boolean.prototype.valueOf.call(Object(false)))
console.log(Boolean.prototype.valueOf(), Boolean.prototype.toString())
console.log(String(new Boolean(true)), new Boolean(true) + "")

for (const value of ["true", 1, {}, null]) {
  try {
    Boolean.prototype.toString.call(value)
  } catch (error) {
    console.log("toString: " + error.constructor.name)
  }
  try {
    Boolean.prototype.valueOf.call(value)
  } catch (error) {
    console.log("valueOf: " + error.constructor.name)
  }
}
