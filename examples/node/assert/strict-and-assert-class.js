//
// node:assert/strict and the Assert class: the strict function's aliases are
// the strict methods, an Assert instance is strict by default and loose with
// strict false, skipPrototype lets deep equality cross prototypes, the diff
// option is checked, and Assert without new is refused.
//

import assert from "node:assert"
import strict, { equal as strictEqualNamed } from "node:assert/strict"

console.log(strict === assert.strict, strict.strict === strict, strict.name)
console.log(strict.equal === assert.strictEqual, strict.deepEqual === assert.deepStrictEqual)
console.log(strict.ok === assert.ok, strict.Assert === assert.Assert)
console.log(strictEqualNamed === assert.strictEqual)
console.log(Object.keys(strict).join(" "))

function show(label, run) {
  try {
    run()
    console.log(label, "passed")
  } catch (error) {
    console.log(label, error.name, error.code, error.operator,
      JSON.stringify(error.message.split("\n")[0]))
  }
}

show("strict.equal(1, '1')", () => strict.equal(1, "1"))
show("strict.deepEqual({a:1}, {a:'1'})", () => strict.deepEqual({ a: 1 }, { a: "1" }))

const strictInstance = new assert.Assert()
console.log(Object.keys(strictInstance).join(" "))
console.log(strictInstance.equal === assert.strictEqual)
show("instance equal(1, '1')", () => strictInstance.equal(1, "1"))

const looseInstance = new assert.Assert({ strict: false })
console.log(Object.keys(looseInstance).join(" "))
show("loose equal(1, '1')", () => looseInstance.equal(1, "1"))
show("loose deepEqual({a:1}, {a:'1'})", () => looseInstance.deepEqual({ a: 1 }, { a: "1" }))

class Point {
  constructor() {
    this.x = 1
  }
}

show("deepStrictEqual across prototypes", () => assert.deepStrictEqual(new Point(), { x: 1 }))
const skipping = new assert.Assert({ skipPrototype: true })
show("skipPrototype deepStrictEqual", () => skipping.deepStrictEqual(new Point(), { x: 1 }))

const full = new assert.Assert({ diff: "full" })
show("diff full deepStrictEqual fail", () => full.deepStrictEqual({ a: 1 }, { a: 2 }))
show("diff invalid", () => new assert.Assert({ diff: "x" }))
show("Assert without new", () => assert.Assert())
console.log(Object.keys(assert.Assert.prototype).join(" "))
console.log(assert.Assert.prototype.equal === assert.equal)
console.log(assert.Assert.prototype.throws === assert.throws)
