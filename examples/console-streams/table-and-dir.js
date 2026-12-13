//
// console.table and console.dir write to standard output, and error and warn format objects,
// arrays, maps and nested values the same way on standard error. The lines alternate between the
// two streams.
//

const rows = [
  { name: "a", count: 1 },
  { name: "b", count: 22 },
]
console.table(rows)
console.error(rows)
console.table([[1, 2], [3, 4]], ["0"])
console.warn(new Map([["key", { nested: [1, 2, 3] }]]))
console.dir({ depth: { one: { two: { three: { four: 4 } } } } })
console.error({ depth: { one: { two: { three: { four: 4 } } } } })
console.dir("a string from dir")
console.warn("a string from warn", 1, true, null, undefined)
console.table("not tabular data")
console.error([1, , 3], new Set(["x"]), Symbol("s"))
console.group("group around a table")
console.table({ x: { value: 1 }, y: { value: 2 } })
console.error({ multi: "line", object: ["with", "an", "array", "that", "is", "long", "enough", "to", "wrap", "here"] })
console.groupEnd()
