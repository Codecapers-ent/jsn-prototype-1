//
// Object.prototype.toLocaleString calls this.toString() with the same this value and returns what
// it returns, so an object's own toString decides the result, and a primitive this is not wrapped
// before the call.
//

const plain = {}
console.log(plain.toLocaleString())

const custom = {
  toString() {
    return "custom text"
  },
}
console.log(custom.toLocaleString())

console.log(Object.prototype.toLocaleString.call([1, 2]))
console.log(Object.prototype.toLocaleString.call(true))

Boolean.prototype.toString = function () {
  return "this is " + typeof this
}
console.log(Object.prototype.toLocaleString.call(false))

const noToString = { toString: 5 }
try {
  noToString.toLocaleString()
} catch (error) {
  console.log(error.constructor.name)
}
try {
  Object.prototype.toLocaleString.call(undefined)
} catch (error) {
  console.log(error.constructor.name)
}
