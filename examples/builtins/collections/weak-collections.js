//
// WeakMap and WeakSet hold objects and non-registered symbols as keys without keeping them alive,
// WeakRef points at an object without keeping it alive, and FinalizationRegistry tracks objects.
// The program prints only what does not depend on when garbage collection runs.
//

const weakMap = new WeakMap()
const key = {}
const symbolKey = Symbol("weak key")
weakMap.set(key, "value").set(symbolKey, "symbol value")
console.log(weakMap.get(key), weakMap.has(key), weakMap.get(symbolKey), weakMap.has({}))
console.log(weakMap.delete(key), weakMap.delete(key), weakMap.has(key))
for (const bad of [1, "string", Symbol.for("registered"), null]) {
  try {
    weakMap.set(bad, 1)
  } catch (error) {
    console.log("WeakMap key " + String(bad) + ": " + error.constructor.name)
  }
}

const weakSet = new WeakSet([key])
console.log(weakSet.has(key), weakSet.add(symbolKey) === weakSet, weakSet.has(symbolKey))
console.log(weakSet.delete(key), weakSet.has(key))
try {
  weakSet.add(5)
} catch (error) {
  console.log("WeakSet value: " + error.constructor.name)
}

const target = { name: "target" }
const reference = new WeakRef(target)
console.log(reference.deref() === target, reference.deref().name)
try {
  new WeakRef(1)
} catch (error) {
  console.log("WeakRef target: " + error.constructor.name)
}

const registry = new FinalizationRegistry(() => {})
const token = {}
registry.register(target, "held value", token)
console.log(registry.unregister(token), registry.unregister(token))
try {
  registry.register(target, target)
} catch (error) {
  console.log("same target and held value: " + error.constructor.name)
}
console.log(Object.prototype.toString.call(reference), Object.prototype.toString.call(registry))
console.log(typeof WeakMap.prototype.clear, typeof WeakMap.prototype.size)
