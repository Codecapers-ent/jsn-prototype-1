// Behaviour: structuredClone
//
// Clones nested objects, maps, dates and cycles, and throws a DataCloneError for a function.
//

const original = { list: [1, { deep: true }], map: new Map([["k", new Set([1, 2])]]),
  when: new Date(0) }
original.self = original
const copy = structuredClone(original)
console.log(copy !== original, copy.self === copy, copy.list[1].deep)
console.log(copy.map.get("k").has(2), copy.when.toISOString())
try {
  structuredClone({ fn() {} })
} catch (error) {
  console.log(error.name)
}
