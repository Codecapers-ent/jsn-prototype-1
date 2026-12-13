//
// Annex B Object.prototype.__proto__ is an accessor property: its getter returns the prototype and
// its setter changes it. An object made with Object.create(null) does not inherit the accessor, so
// __proto__ is an ordinary own data property there.
//

const descriptor = Object.getOwnPropertyDescriptor(Object.prototype, "__proto__")
console.log(typeof descriptor.get, typeof descriptor.set, descriptor.enumerable, descriptor.configurable)

const base = { greet: "hello" }
const child = {}
console.log(child.__proto__ === Object.prototype)
child.__proto__ = base
console.log(Object.getPrototypeOf(child) === base, child.greet)
console.log(Object.hasOwn(child, "__proto__"))

child.__proto__ = 42
console.log(Object.getPrototypeOf(child) === base)

child.__proto__ = null
console.log(Object.getPrototypeOf(child), child.__proto__)

console.log(descriptor.get.call(5) === Number.prototype)
console.log(descriptor.set.call(5, {}))

const bare = Object.create(null)
console.log(bare.__proto__)
bare.__proto__ = base
console.log(Object.getPrototypeOf(bare), bare.greet)
console.log(Object.hasOwn(bare, "__proto__"), bare.__proto__ === base)

try {
  Object.preventExtensions(base)
  const other = {}
  base.__proto__ = other
} catch (error) {
  console.log(error.constructor.name)
}
try {
  descriptor.set.call(undefined, {})
} catch (error) {
  console.log(error.constructor.name)
}
