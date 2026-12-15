//
// Writes and escapes query strings with node:querystring: arrays, numbers, booleans, bigints,
// values that become empty, other separators, a custom encoder and characters beyond ASCII.
//

import querystring, { escape, unescape, encode } from "node:querystring"

console.log(querystring.stringify({ a: [1, 2], b: "x y", c: "" }))
console.log(querystring.stringify({ n: 1.5, big: 10n, yes: true, inf: Infinity, nan: NaN }))
console.log(querystring.stringify({ none: null, missing: undefined, object: { a: 1 }, list: [] }))
console.log(querystring.stringify({ a: 1, b: 2 }, ";", ":"))
console.log(encode({ "é": "€ & =" }))
console.log(querystring.stringify({ a: "b c" }, null, null, { encodeURIComponent: text => `<${text}>` }))
console.log(escape("a&b=c d/é😀"), unescape("%E2%82%AC+%zz"))
console.log(querystring.unescape("a+b", true), querystring.unescape("a+b"))
try {
  escape("\ud800")
} catch (error) {
  console.log(error.name, error.code, error.message)
}
