// Behaviour: console methods beyond log
//
// Counts, groups, tables and asserts as node's console does.
//

console.count("calls")
console.count("calls")
console.group("group")
console.log("indented")
console.groupEnd()
console.table([{ a: 1, b: "x" }, { a: 2, b: "y" }])
console.assert(1 === 2, "assertion message")
console.dir({ nested: { deeper: { deepest: {} } } }, { depth: 0 })
