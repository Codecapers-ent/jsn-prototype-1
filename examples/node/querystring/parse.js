//
// Parses query strings with node:querystring: repeated keys, `+` as a space, escaped characters,
// malformed escapes kept as they are, other separators and a limit on the number of keys.
//

import querystring from "node:querystring"
import { decode } from "querystring"

function show(result) {
  console.log(JSON.stringify(result), Object.getPrototypeOf(result))
}

show(querystring.parse("a=1&a=2&b=x%20y&c"))
show(querystring.parse("name=Ada+Lovelace&city=London"))
show(querystring.parse("euro=%E2%82%AC&bad=%zz&cut=%E2%82&lone=%"))
show(querystring.parse("a:1;b:2;b:3", ";", ":"))
show(querystring.parse("a=1&b=2&c=3", null, null, { maxKeys: 2 }))
show(querystring.parse("A=B&c=d", null, null, { decodeURIComponent: text => text.toLowerCase() }))
show(querystring.parse("&&=&x=&=y&"))
show(decode("__proto__=1&constructor=2"))
