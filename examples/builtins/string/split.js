//
// String.prototype.split cuts a string at a separator, string or regular expression, with an
// optional limit. Capture groups in a regular expression separator go into the result.
//

console.log(JSON.stringify("a,b,,c".split(",")))
console.log(JSON.stringify("a,b,,c".split(",", 2)))
console.log(JSON.stringify("abc".split("")))
console.log(JSON.stringify("abc".split()))
console.log(JSON.stringify("".split(",")), JSON.stringify("".split("")))
console.log(JSON.stringify("a1b22c333".split(/\d+/)))
console.log(JSON.stringify("a1b2c".split(/(\d)/)))
console.log(JSON.stringify("one  two   three".split(/\s+/)))
console.log(JSON.stringify("2026-12-13".split("-").map(Number)))
console.log(JSON.stringify("a😀b".split("")))
console.log(JSON.stringify("abc".split("", 0)), JSON.stringify("abc".split(undefined, 0)))
console.log(JSON.stringify("test".split("test")))
