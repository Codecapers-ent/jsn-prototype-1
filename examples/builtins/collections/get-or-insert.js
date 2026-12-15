//
// Map and WeakMap getOrInsert and getOrInsertComputed: read a key's value, or store a default
// first. The computed form calls its callback only when the key is missing.
//

const counts = new Map()
for (const word of "the cat and the hat and the bat".split(" ")) {
  counts.set(word, counts.getOrInsert(word, 0) + 1)
}
console.log([...counts])

const groups = new Map()
for (const n of [1, 2, 3, 4, 5, 6]) {
  groups.getOrInsertComputed(n % 3, (key) => {
    console.log("making group", key)
    return []
  }).push(n)
}
console.log([...groups])

const cache = new WeakMap()
const key = {}
console.log(cache.getOrInsertComputed(key, () => "computed once"), cache.getOrInsert(key, "ignored"))
try {
  cache.getOrInsert(1, "x")
} catch (error) {
  console.log(`${error.name}: ${error.message}`)
}
