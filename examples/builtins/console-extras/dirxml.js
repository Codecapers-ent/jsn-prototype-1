//
// console.dirxml prints its arguments the way console.log does: strings without quotes, other
// values inspected, separated by spaces, and indented inside a group.
//

console.dirxml("a string", 42, true, null, undefined)
console.dirxml({ nested: { values: [1, "two", { three: 3 }] } })
console.dirxml([1, 2, 3], new Map([["key", "value"]]), new Set([1]))
console.dirxml("%s is %d", "format", 7)
console.dirxml()
console.group("Group")
console.dirxml("indented", { by: "the group" })
console.groupEnd()
