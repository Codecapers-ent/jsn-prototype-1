//
// Sends a customer record through JSON and back: encodes the values JSON has no syntax for, checks
// that the round trip gives back an equal record, renames keys to snake_case and back, redacts
// secrets, prints a canonical form, and shows what JSON.stringify and JSON.parse do with values
// and text at the edges.
//

import { encode, decode } from "./lib/codec.js"
import {
  renameKeys,
  toSnakeCase,
  toCamelCase,
  redact,
  canonicalJson,
  differences,
} from "./lib/transforms.js"
import { sampleCustomer } from "./lib/sample-data.js"

const customer = sampleCustomer()
const text = encode(customer)
console.log("encoded:")
console.log(text)

const decoded = decode(text)
console.log("")
const decodedTypes = [
  decoded.joinedAt.constructor.name,
  typeof decoded.lifetimeCents,
  decoded.tags.constructor.name,
  decoded.preferences.constructor.name,
]
console.log(`types after the round trip: ${decodedTypes.join(" ")}`)
console.log(`differences after the round trip: ${JSON.stringify(differences(customer, decoded))}`)
decoded.orders[1].totalCents += 1n
decoded.tags.add("returning")
console.log(`differences after two changes: ${JSON.stringify(differences(customer, decoded))}`)
console.log(`the second order now costs ${decoded.orders[1].totalCents} cents`)

const encodedCustomer = JSON.parse(encode(customer))
const plain = JSON.parse(redact(encodedCustomer, ["password", "email", "lifetimeCents"]))
console.log("")
console.log(`redacted: ${plain.password}, ${plain.email}, ${plain.lifetimeCents}`)

const snake = renameKeys(encodedCustomer, toSnakeCase)
console.log(`snake_case keys: ${Object.keys(snake).join(", ")}`)
console.log(`nested snake_case keys: ${Object.keys(snake.orders[0]).join(", ")}`)
const camel = renameKeys(snake, toCamelCase)
console.log(`back to camelCase: ${canonicalJson(camel) === canonicalJson(encodedCustomer)}`)

console.log("")
console.log(`canonical: ${canonicalJson({
  zebra: 1,
  apple: {
    delta: [3, {
      beta: 2,
      alpha: 1,
    }],
    charlie: true,
  },
})}`)

console.log("")
console.log("edges of JSON.stringify:")
console.log(JSON.stringify({
  undefinedValue: undefined,
  functionValue() {
    return 1
  },
  symbolValue: Symbol("hidden"),
  notANumber: Number.NaN,
  infinite: -Infinity,
  negativeZero: -0,
  nested: [undefined, () => 1, Symbol("gone")],
}))
console.log(JSON.stringify("\u0007 \ud800 \u{1F600} </script>"))
console.log(JSON.stringify([1, [2, [3]]], null, ". "))
console.log(JSON.stringify({
  keep: 1,
  drop: 2,
  also: {
    keep: 3,
    drop: 4,
  },
}, ["keep", "also"]))
console.log(JSON.stringify({
  toJSON(key) {
    return `toJSON called with key "${key}"`
  },
}))
const edgeValues = [undefined, null, "text", new Date(0)]
console.log(edgeValues.map((value) => String(JSON.stringify(value))).join(" "))
const cyclic = {
  name: "loop",
}
cyclic.self = cyclic
try {
  JSON.stringify(cyclic)
} catch (error) {
  console.log(`a cycle throws a ${error.name}`)
}
try {
  JSON.stringify({
    big: 1n,
  })
} catch (error) {
  console.log(`a BigInt without a replacer throws a ${error.name}`)
}

console.log("")
console.log("edges of JSON.parse:")
const order = []
//
// Records the order the keys reach it, drops the key c and multiplies every number by ten.
//
function reviver(key, value) {
  order.push(key || "(root)")
  if (key === "c") {
    return undefined
  }
  if (typeof value === "number") {
    return value * 10
  }
  return value
}

const revived = JSON.parse('{"a": [1, 2], "b": {"c": "drop me", "d": 4}}', reviver)
console.log(`reviver order: ${order.join(" ")}`)
console.log(`revived: ${JSON.stringify(revived)}`)
console.log(`parsed numbers: ${JSON.parse("[1e3, -0.5, 1E-2, 0]").join(" ")}`)
console.log(`parsed escapes: ${JSON.parse('"\\u0041\\n\\/\\\\"').length} characters`)
for (const bad of ["{'single': 1}", "[1, 2,]", "01", '{"a" 1}', "", "undefined", '"\t"']) {
  try {
    JSON.parse(bad)
    console.log(`parsed ${JSON.stringify(bad)}`)
  } catch (error) {
    console.log(`${JSON.stringify(bad)} throws a ${error.name}`)
  }
}
console.log(`duplicate keys keep the last: ${JSON.parse('{"x": 1, "x": 2}').x}`)
const withProtoKey = JSON.parse('{"__proto__": 1}')
console.log(`__proto__ is an ordinary key: ${Object.hasOwn(withProtoKey, "__proto__")}`)
