//
// Object.keys, Object.values and Object.entries list own enumerable string keys: integer keys
// first in ascending order, then other strings in the order they were added. Symbols and
// non-enumerable properties are left out.
//

const record = { b: 1, 2: "two", a: 2, 1: "one", [Symbol("hidden")]: 3 }
Object.defineProperty(record, "secret", { value: 4, enumerable: false })

console.log(Object.keys(record).join(","))
console.log(Object.values(record).join(","))
for (const [key, value] of Object.entries(record)) {
  console.log(key + " => " + value)
}

console.log(Object.keys("hey").join(","))
console.log(Object.values("hey").join(","))
console.log(
  Object.entries([7, 8])
    .map((pair) => pair.join(":"))
    .join(" "),
)
console.log(Object.keys(42).length)

const inherited = Object.create({ fromPrototype: true })
inherited.own = true
console.log(Object.keys(inherited).join(","))
for (const key in inherited) {
  console.log("for-in sees " + key)
}

try {
  Object.keys(null)
} catch (error) {
  console.log(error instanceof TypeError)
}
