// Uses symbols as unique property keys that stay out of ordinary key lists.
const id = Symbol("id")
const otherId = Symbol("id")
console.log(typeof id, id.toString(), id.description, id === otherId)

const user = { name: "Mo", [id]: 123 }
user[otherId] = 456
console.log(user[id], user[otherId])
console.log("keys:", Object.keys(user), "json:", JSON.stringify(user))
console.log("symbol keys:", Object.getOwnPropertySymbols(user).map(symbol => symbol.toString()))
console.log("all keys:", Reflect.ownKeys(user).length)
for (const key in user) {
  console.log("for-in sees", key)
}

const shared = Symbol.for("app.shared")
console.log("registry returns the same symbol:", Symbol.for("app.shared") === shared, Symbol.keyFor(shared), Symbol.keyFor(id))

try {
  `${id}`
} catch (error) {
  console.log("a symbol does not convert to a string implicitly:", error.name)
}
try {
  new Symbol()
} catch (error) {
  console.log("Symbol is not a constructor:", error.name)
}

const HIDDEN = Symbol("hidden")
class Cache {
  constructor() {
    this[HIDDEN] = new Map()
  }
  remember(key, value) {
    this[HIDDEN].set(key, value)
    return this
  }
  recall(key) {
    return this[HIDDEN].get(key)
  }
}
const cache = new Cache().remember("a", 1)
console.log(cache.recall("a"), Object.keys(cache).length)
console.log("description of an empty symbol:", Symbol().description, Symbol("").description === "")
