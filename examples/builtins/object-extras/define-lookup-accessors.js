//
// The Annex B methods __defineGetter__ and __defineSetter__ add an enumerable, configurable getter
// or setter, and __lookupGetter__ and __lookupSetter__ find the getter or setter of a property on
// the object or its prototype chain, returning undefined for a data property.
//

const box = { stored: 0 }
box.__defineGetter__("value", function () {
  return this.stored * 2
})
box.__defineSetter__("value", function (input) {
  this.stored = input
})
box.value = 21
console.log(box.value, box.stored)

const descriptor = Object.getOwnPropertyDescriptor(box, "value")
console.log(descriptor.enumerable, descriptor.configurable)
console.log(box.__lookupGetter__("value") === descriptor.get)
console.log(box.__lookupSetter__("value") === descriptor.set)

const derived = Object.create(box)
console.log(derived.__lookupGetter__("value") === descriptor.get)
console.log(derived.__lookupSetter__("missing"))
console.log(box.__lookupGetter__("stored"))

const onlyGetter = {}
onlyGetter.__defineGetter__("name", () => "first")
console.log(onlyGetter.__lookupSetter__("name"))

const shadow = Object.create({ get name() { return "inherited" } })
Object.defineProperty(shadow, "name", { value: "own data", configurable: true })
console.log(shadow.__lookupGetter__("name"))

try {
  box.__defineGetter__("bad", 5)
} catch (error) {
  console.log(error.constructor.name)
}
try {
  Object.defineProperty(onlyGetter, "fixed", { value: 1 })
  onlyGetter.__defineSetter__("fixed", () => {})
} catch (error) {
  console.log(error.constructor.name)
}
