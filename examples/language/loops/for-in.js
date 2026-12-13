// Lists enumerable keys with for-in, including inherited ones, array indices and the key order.
const parent = { inherited: true }
const child = Object.create(parent)
child.own = 1
child.another = 2
const keys = []
for (const key in child) {
  keys.push(Object.hasOwn(child, key) ? key : `${key} (inherited)`)
}
console.log(keys.join(", "))

const scores = { zed: 3, 10: "ten", amy: 1, 2: "two" }
for (const key in scores) {
  console.log(key, typeof key, scores[key])
}

const list = ["a", "b", "c"]
list.extra = "property"
for (const index in list) {
  console.log("array key", index)
}

const hidden = Object.defineProperty({ visible: 1 }, "hidden", { value: 2, enumerable: false })
for (const key in hidden) {
  console.log("enumerable only:", key)
}

for (const key in null) {
  console.log("never runs")
}
for (const key in undefined) {
  console.log("never runs")
}
let runs = 0
for (const key in "abc") {
  runs++
}
console.log("a string has", runs, "index keys")

const shrinking = { first: 1, second: 2, third: 3 }
const visited = []
for (const key in shrinking) {
  visited.push(key)
  delete shrinking.second
}
console.log("a key deleted before it is reached is skipped:", visited.join(","))
