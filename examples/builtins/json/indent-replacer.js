//
// JSON.stringify with its replacer and space arguments: an array replacer picks keys, a function
// replacer can change or drop each value, and space indents with spaces or a string.
//

const data = {
  name: "jsn",
  tags: ["fast", "small"],
  nested: { deep: { value: 1 } },
  empty: {},
  none: [],
}
console.log(JSON.stringify(data, null, 2))
console.log(JSON.stringify(data, null, "--"))
console.log(JSON.stringify([1, [2, { a: 3 }]], null, 1))
console.log(JSON.stringify({ a: 1 }, null, 20) === JSON.stringify({ a: 1 }, null, 10))
console.log(JSON.stringify({ a: 1 }, null, "abcdefghijklmnop"))
console.log(JSON.stringify({ a: 1 }, null, 0), JSON.stringify({ a: 1 }, null, ""))

console.log(JSON.stringify(data, ["name", "nested", "deep"]))
console.log(JSON.stringify({ 1: "one", 2: "two" }, [1, "1", 2]))

const calls = []
const replaced = JSON.stringify({ keep: 1, drop: 2, list: [3, 4] }, function (key, value) {
  calls.push(JSON.stringify(key) + (key in this ? "" : "?"))
  if (key === "drop") {
    return undefined
  }
  if (typeof value === "number") {
    return value * 10
  }
  return value
})
console.log(replaced)
console.log(calls.join(" "))

console.log(JSON.stringify("top", (key, value) => (key === "" ? "replaced root" : value)))
console.log(
  JSON.stringify({ when: new Date(0) }, (key, value) => (key === "when" ? typeof value : value)),
)
