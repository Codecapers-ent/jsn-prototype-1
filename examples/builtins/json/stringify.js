//
// JSON.stringify turns values into JSON text. It leaves out undefined, functions and symbols in
// objects, writes them as null in arrays, writes non-finite numbers as null and escapes strings.
//

console.log(JSON.stringify({ a: 1, b: "two", c: [true, null], d: { e: 1.5 } }))
console.log(JSON.stringify([undefined, () => {}, Symbol("s"), NaN, Infinity, -0]))
console.log(JSON.stringify({ skip: undefined, fn() {}, [Symbol("k")]: 1, keep: 0 }))
console.log(
  JSON.stringify(undefined),
  JSON.stringify(() => {}),
  JSON.stringify(Symbol("s")),
)
console.log(JSON.stringify('quote " backslash \\ newline \n tab \t control \u0001 unicode é 😀'))
console.log(JSON.stringify("\ud800 lone \udfff"), JSON.stringify("  "))
console.log(JSON.stringify(new Date(Date.UTC(2026, 0, 2, 3, 4, 5, 6))))
console.log(JSON.stringify([new Number(3), new String("s"), new Boolean(false)]))
console.log(
  JSON.stringify({
    map: new Map([[1, 2]]),
    set: new Set([1]),
    regexp: /x/g,
    error: new Error("e"),
  }),
)
console.log(JSON.stringify({ 2: "b", 1: "a", z: 1, y: 2 }))
console.log(JSON.stringify(null), JSON.stringify("text"), JSON.stringify(42), JSON.stringify(true))
console.log(JSON.stringify(Object.create({ inherited: 1 })), JSON.stringify([, 1]))
console.log(JSON.stringify(new Uint8Array([1, 2])), JSON.stringify(1e21), JSON.stringify(1e-7))

const cyclic = { name: "cycle" }
cyclic.self = cyclic
try {
  JSON.stringify(cyclic)
} catch (error) {
  console.log(error.constructor.name)
}
try {
  JSON.stringify({ big: 10n })
} catch (error) {
  console.log(error.constructor.name)
}
BigInt.prototype.toJSON = function () {
  return this.toString() + "n"
}
console.log(JSON.stringify({ big: 10n }))
delete BigInt.prototype.toJSON
