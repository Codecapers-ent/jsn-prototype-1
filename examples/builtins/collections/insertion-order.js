//
// Maps and Sets iterate in insertion order even after deletes and re-inserts, and an iterator that
// is already running sees entries added later.
//

const map = new Map()
for (const key of ["d", "a", "c", "b"]) {
  map.set(key, key.toUpperCase())
}
map.delete("a")
map.set("a", "again")
map.set("d", "updated")
console.log([...map].map(([key, value]) => key + value).join(" "))

const iterator = map.keys()
console.log(iterator.next().value)
map.set("e", "E")
map.delete("c")
console.log([...iterator].join(","))
console.log(JSON.stringify(iterator.next()))

const big = new Map()
for (let index = 0; index < 10000; index++) {
  big.set("key" + index, index)
}
for (let index = 0; index < 10000; index += 2) {
  big.delete("key" + index)
}
let sum = 0
for (const value of big.values()) {
  sum += value
}
console.log(big.size, sum, big.get("key9999"), big.has("key0"))

const set = new Set()
for (let index = 0; index < 5; index++) {
  set.add(index)
}
set.delete(0)
set.add(0)
console.log([...set].join(","))
