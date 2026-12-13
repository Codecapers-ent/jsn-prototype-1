//
// console.log with primitive values: a string at the top level prints as it is, other values print
// as the inspector shows them, and several arguments are joined with spaces.
//

console.log("plain string", 42, -0, 0, 1.5, NaN, -Infinity, 10n, true, null, undefined)
console.log(Symbol("description"), Symbol(), Symbol.iterator)
console.log()
console.log("")
console.log("tab\tand\nnewline stay as they are")
console.log(1e21, 1e-7, 0.1 + 0.2, 2 ** 53, -1e-7)
console.log("%s is %d years and %i days", "Ada", 36.6, 12.9)
console.log("%f %j %%", "3.25", { json: [1, "two"] })
console.log("%s|%s|%s|%s", 5n, -0, null, Symbol("s"))
console.log("%d %d %i", "42abc", 7n, "0x10")
console.log("%c styled text is plain", "color: red")
console.log("%s", "extra", "arguments", 1)
console.log("%x is not a specifier", 5)
console.log("100%", "complete")
console.log("%O", { nested: { deeper: { deepest: { gone: 1 } } } })
console.log("%s", { object: { inner: 1 } }, "and", [1, [2, [3]]])
