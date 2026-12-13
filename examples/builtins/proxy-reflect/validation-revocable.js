//
// Practical proxies: a set trap that validates values, a get trap that supplies defaults, a
// revocable proxy that stops working once revoked, and the invariants that stop a trap from lying
// about non-configurable properties.
//

const person = new Proxy(
  {},
  {
    set(target, key, value) {
      if (key === "age" && !Number.isInteger(value)) {
        throw new TypeError("age must be an integer")
      }
      target[key] = value
      return true
    },
  },
)
person.age = 30
try {
  person.age = "old"
} catch (error) {
  console.log(error.message)
}
console.log(person.age)

const withDefaults = new Proxy(
  { known: 1 },
  {
    get: (target, key, receiver) =>
      key in target ? Reflect.get(target, key, receiver) : `default for ${String(key)}`,
  },
)
console.log(withDefaults.known, withDefaults.unknown, withDefaults[Symbol.iterator])

const negativeIndexes = new Proxy([10, 20, 30], {
  get(target, key, receiver) {
    const index = Number(key)
    return Number.isInteger(index) && index < 0
      ? target[target.length + index]
      : Reflect.get(target, key, receiver)
  },
})
console.log(
  negativeIndexes[-1],
  negativeIndexes[0],
  negativeIndexes.length,
  negativeIndexes.map((value) => value / 10).join(","),
)

const { proxy, revoke } = Proxy.revocable({ alive: true }, {})
console.log(proxy.alive)
revoke()
revoke()
try {
  proxy.alive
} catch (error) {
  console.log("after revoke: " + error.constructor.name)
}

const fixed = Object.defineProperty({}, "constant", {
  value: 1,
  configurable: false,
  writable: false,
})
const liar = new Proxy(fixed, { get: () => 2, has: () => false, ownKeys: () => [] })
for (const action of [() => liar.constant, () => "constant" in liar, () => Object.keys(liar)]) {
  try {
    action()
  } catch (error) {
    console.log("invariant: " + error.constructor.name)
  }
}

const refusing = new Proxy(
  {},
  { set: () => false, deleteProperty: () => false, defineProperty: () => false },
)
for (const action of [
  () => {
    refusing.x = 1
  },
  () => {
    delete refusing.x
  },
  () => Object.defineProperty(refusing, "x", { value: 1 }),
]) {
  try {
    action()
    console.log("allowed")
  } catch (error) {
    console.log("refused: " + error.constructor.name)
  }
}
console.log(
  Reflect.set(refusing, "x", 1),
  Reflect.deleteProperty(refusing, "x"),
  Reflect.defineProperty(refusing, "x", {}),
)
console.log(
  typeof new Proxy(function () {}, {}),
  typeof new Proxy({}, {}),
  Array.isArray(new Proxy([], {})),
)
try {
  new Proxy({}, null)
} catch (error) {
  console.log(error.constructor.name)
}
