//
// JSON.parse reads JSON text and throws a SyntaxError on anything JSON does not allow. A reviver
// function sees every value, innermost first, and can change or remove it.
//

const parsed = JSON.parse('{"a":[1,2,{"b":null}],"c":"\\u00e9\\n","d":-1.5e3,"e":true}')
console.log(parsed.a[2].b, parsed.c, parsed.d, parsed.e, Array.isArray(parsed.a))
console.log(JSON.parse(" 42 "), JSON.parse('"text"'), JSON.parse("null"), JSON.parse("[]").length)
console.log(
  JSON.parse('{"__proto__": 1}').__proto__,
  Object.keys(JSON.parse('{"__proto__": 1}')).join(","),
)
console.log(
  JSON.parse('{"a": 1, "a": 2}').a,
  JSON.parse("1E2"),
  JSON.parse("-0"),
  JSON.parse('"\\ud83d\\ude00"'),
)
console.log(JSON.parse("12345678901234567890"), JSON.parse("1e400"), JSON.parse('"\\/"'))

const badInputs = [
  "{a:1}",
  "[1,]",
  "'single'",
  "01",
  "1.",
  ".5",
  "NaN",
  "undefined",
  '"\t"',
  "",
  '{"a":1}x',
  "[1 2]",
  "+1",
  "0x10",
]
for (const input of badInputs) {
  try {
    JSON.parse(input)
    console.log("accepted " + JSON.stringify(input))
  } catch (error) {
    console.log("rejected " + JSON.stringify(input) + " with " + error.constructor.name)
  }
}

const order = []
const revived = JSON.parse(
  '{"date":"2026-01-02T00:00:00.000Z","n":[1,2],"drop":true}',
  function (key, value) {
    order.push(key === "" ? "(root)" : key)
    if (key === "date") {
      return new Date(value)
    }
    if (key === "drop") {
      return undefined
    }
    if (typeof value === "number") {
      return value + 100
    }
    return value
  },
)
console.log(order.join(" "))
console.log(revived.date.getUTCFullYear(), revived.n.join(","), "drop" in revived)
console.log(JSON.parse("[1,2]", (key, value) => (Array.isArray(value) ? value.length : value)))
console.log(
  JSON[Symbol.toStringTag],
  typeof JSON.parse,
  JSON.stringify(JSON.parse(JSON.stringify({ round: ["trip", 1] }))),
)

// The reviver's third argument has the source text of each primitive it has not replaced, so a
// big number can keep its digits.
const sources = JSON.parse('{"big": 12345678901234567890, "list": [1.0, "x", true]}', (key, value, context) =>
  typeof value === "number" && context.source.length > 15 ? BigInt(context.source) : value,
)
console.log(typeof sources.big, String(sources.big))
const seen = []
JSON.parse("[1.50, {\"k\": null}]", (key, value, context) => {
  seen.push(key + "=" + ("source" in context ? context.source : "(none)"))
  return value
})
console.log(seen.join(" "))
const replacedSources = []
JSON.parse('{"a": 1, "b": 2}', function (key, value, context) {
  if (key === "a") {
    this.b = 3
  }
  replacedSources.push(key + ":" + context.source)
  return value
})
console.log(replacedSources.join(" "))
