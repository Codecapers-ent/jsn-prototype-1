// Behaviour: querystring
//
// Parses and writes query strings with repeated keys and escaped characters.
//

import querystring from "node:querystring"

console.log(JSON.stringify(querystring.parse("a=1&a=2&b=x%20y&c")))
console.log(querystring.stringify({ a: [1, 2], b: "x y", c: "" }))
console.log(querystring.escape("a&b=c"), querystring.unescape("%E2%82%AC"))
