//
// String.raw and tagged templates: a tag receives the cooked strings, the raw strings and the
// substituted values, and the same call site passes the same strings array each time.
//

console.log(String.raw`a\nb${1 + 1}\t`)
console.log(String.raw({ raw: ["x", "y", "z"] }, 1, 2, 3))
console.log(String.raw({ raw: "abc" }, "-", "+"))

function tag(strings, ...values) {
  return JSON.stringify({ cooked: strings, raw: strings.raw, values })
}
console.log(tag`one ${"two"} three ${4}`)
console.log(tag`A\x42`)
console.log(tag`\unicode`)

const seen = []
function remember(strings) {
  seen.push(strings)
  return strings
}
for (let index = 0; index < 2; index++) {
  remember`same site`
}
console.log(seen[0] === seen[1], Object.isFrozen(seen[0]), Object.isFrozen(seen[0].raw))

const name = "world"
console.log(`multi
line ${name.toUpperCase()} ${`nested ${1 + 2}`}`)
console.log(`${[1, 2]} ${{}} ${null} ${undefined} ${0.1 + 0.2}`)
