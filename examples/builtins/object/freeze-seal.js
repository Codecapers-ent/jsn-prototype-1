//
// Object.freeze, Object.seal and Object.preventExtensions each lock an object a step further.
// Module code is strict, so a write the lock refuses throws a TypeError.
//

function attempt(label, action) {
  try {
    action()
    console.log(label + ": allowed")
  } catch (error) {
    console.log(label + ": " + error.constructor.name)
  }
}

const frozen = Object.freeze({ value: 1, nested: { inner: 1 } })
attempt("write to frozen", () => {
  frozen.value = 2
})
attempt("add to frozen", () => {
  frozen.extra = 1
})
attempt("delete from frozen", () => {
  delete frozen.value
})
attempt("write inside frozen", () => {
  frozen.nested.inner = 2
})
console.log(frozen.value, frozen.nested.inner)
console.log(Object.isFrozen(frozen), Object.isSealed(frozen), Object.isExtensible(frozen))

const sealed = Object.seal({ value: 1 })
attempt("write to sealed", () => {
  sealed.value = 2
})
attempt("add to sealed", () => {
  sealed.extra = 1
})
attempt("delete from sealed", () => {
  delete sealed.value
})
console.log(sealed.value)
console.log(Object.isFrozen(sealed), Object.isSealed(sealed), Object.isExtensible(sealed))

const closed = Object.preventExtensions({ value: 1 })
attempt("add to closed", () => {
  closed.extra = 1
})
attempt("delete from closed", () => {
  delete closed.value
})
console.log(Object.keys(closed).length, Object.isExtensible(closed))
console.log(Object.isFrozen(closed))

console.log(Object.isFrozen(1), Object.freeze(5))
console.log(Object.isFrozen(Object.preventExtensions({})))

const frozenArray = Object.freeze([1, 2])
attempt("push to frozen array", () => frozenArray.push(3))
console.log(frozenArray.length)

// A typed array over a resizable buffer can change length, so it stays extensible.
{
  const view = new Uint8Array(new ArrayBuffer(4, { maxByteLength: 8 }), 0, 0)
  console.log("prevent extensions:", Reflect.preventExtensions(view), Object.isExtensible(view))
  try {
    Object.freeze(view)
  } catch (error) {
    console.log("freeze: " + error.constructor.name)
  }
  console.log("Object.prototype's prototype:", Reflect.setPrototypeOf(Object.prototype, {}))
}
