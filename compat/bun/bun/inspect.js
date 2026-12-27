// Behaviour: Bun.inspect and Bun.inspect.table
//
// Prints values in Bun's own format, which differs from node's util.inspect.
//

class Point {
  constructor() {
    this.x = 1
    this.name = "p"
  }
}
for (const value of [{ a: 1, b: "two", c: [1, 2, 3], d: { e: { f: {} } } }, new Point(),
  new Map([["a", 1]]), new Set([1, "b"]), "text", null, 1n, Symbol("s"), [undefined]]) {
  console.log(Bun.inspect(value))
}
console.log(Bun.inspect({ a: { b: 1 } }, { compact: true }), Bun.inspect({ b: 1, a: 2 }, { sorted: true }))
console.log(Bun.inspect.table([{ a: 1, b: "x" }, { a: 2, b: "y" }]))
console.log(Bun.inspect.table([{ a: 1, b: "x" }], ["b"]))
console.log(Bun.inspect({ [Bun.inspect.custom]: () => "custom" }))
