// Behaviour: Bun.deepEquals and Bun.deepMatch
//
// Compares nested values, loosely and strictly.
//

class Point {
  constructor() {
    this.x = 1
  }
}
for (const [a, b] of [[{ a: [1, { b: 2 }] }, { a: [1, { b: 2 }] }], [{ a: undefined }, {}],
  [[1, , 2], [1, undefined, 2]], [new Map([[1, 2]]), new Map([[1, 2]])], [new Set([1]), new Set([2])],
  [NaN, NaN], [0, -0], [new Point(), { x: 1 }], [new Date(1), new Date(1)], [/a/g, /a/i]]) {
  console.log(Bun.deepEquals(a, b), Bun.deepEquals(a, b, true))
}
console.log(Bun.deepMatch({ a: 1 }, { a: 1, b: 2 }), Bun.deepMatch({ a: 1, c: 3 }, { a: 1 }))
