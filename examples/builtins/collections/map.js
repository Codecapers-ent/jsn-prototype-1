//
// Map keeps keys of any type in insertion order and compares them with SameValueZero, so NaN finds
// itself and -0 and +0 are one key.
//

const map = new Map([
  ["a", 1],
  [2, "two"],
])
const objectKey = { id: 1 }
map.set(objectKey, "object").set(NaN, "not a number").set(-0, "zero")
console.log(
  map.size,
  map.get("a"),
  map.get(2),
  map.get("2"),
  map.get(objectKey),
  map.get({ id: 1 }),
)
console.log(map.get(NaN), map.get(0), map.has(+0), map.has("missing"))
console.log([...map.keys()].map(String).join(","))
console.log(Object.is([...map.keys()].at(-1), -0))

map.set("a", 100)
console.log([...map.entries()][0].join("="))
console.log(map.delete("a"), map.delete("a"), map.size)
map.set("a", 1)
console.log([...map.keys()].at(-1))

const seen = []
map.forEach(function (value, key, whole) {
  seen.push(typeof key)
  if (key === 2) {
    whole.delete(objectKey)
    whole.set("added during forEach", true)
  }
})
console.log(seen.join(","))
console.log(map.has("added during forEach"))

map.clear()
console.log(map.size, [...map].length)

const counts = new Map()
for (const word of "the cat and the hat and the bat".split(" ")) {
  counts.set(word, (counts.get(word) ?? 0) + 1)
}
console.log([...counts].map(([word, count]) => word + ":" + count).join(" "))
console.log(JSON.stringify(Object.fromEntries(counts)))
console.log(new Map().get("x"), new Map([[1, 1]]).set(1, 2).get(1))
try {
  new Map([1, 2])
} catch (error) {
  console.log(error.constructor.name)
}
console.log(Map.prototype[Symbol.iterator] === Map.prototype.entries, Map.name, Map.length)
