// Reads and writes properties with dot and bracket syntax, on objects, arrays and primitives.
const record = { "first name": "Ada", 1: "one", nested: { list: [10, 20, 30] } }
console.log(record["first name"], record[1], record["1"], record.nested.list[2])
const key = "nested"
console.log(record[key]["list"][0], record[key].list.length)

record.added = "new"
record["with space"] = true
console.log(Object.keys(record).join(" | "))

const list = [1, 2, 3]
list[5] = 6
console.log(list.length, list, 4 in list)
list.length = 2
console.log("truncated:", list)

console.log("abc".length, "abc"[1], (5).toFixed(1), 5..toString(), 5 .toString(), true.toString())
console.log("missing property:", record.notThere, "missing deeper throws:", (() => {
  try {
    return record.notThere.deeper
  } catch (error) {
    return error.name
  }
})())

const numberKey = { 1.5: "a decimal key", 1e3: "an exponent key" }
console.log(numberKey["1.5"], numberKey["1000"], Object.keys(numberKey))

const objectKey = {}
objectKey[{ toString: () => "custom" }] = "keyed by toString"
console.log(objectKey.custom)

console.log(globalThis.Math === Math, typeof globalThis)
