//
// Symbols are unique property keys with an optional description. Symbol.for shares one symbol per
// key across the program, and Symbol.keyFor finds the key of a shared symbol.
//

const first = Symbol("id")
const second = Symbol("id")
console.log(first === second, first.description, first.toString(), String(second))
console.log(Symbol().description, Symbol("").description === "", Symbol().toString())
console.log(typeof first, typeof Object(first), Object(first) == first)

const shared = Symbol.for("app.key")
console.log(shared === Symbol.for("app.key"), Symbol.keyFor(shared), Symbol.keyFor(first))
console.log(Symbol.for("app.key").description)

const record = { [first]: "first", visible: true }
record[second] = "second"
console.log(Object.keys(record).join(","), JSON.stringify(record))
console.log(
  Object.getOwnPropertySymbols(record)
    .map((symbol) => symbol.description)
    .join(","),
)
console.log(Reflect.ownKeys(record).length, record[first], record[second])

try {
  first + ""
} catch (error) {
  console.log(error.constructor.name)
}
try {
  new Symbol()
} catch (error) {
  console.log(error.constructor.name)
}
try {
  Symbol.keyFor("not a symbol")
} catch (error) {
  console.log(error.constructor.name)
}
console.log(`${first.description}`, [first].length, first.valueOf() === first)
