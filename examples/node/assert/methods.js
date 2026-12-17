//
// The assertion methods of node:assert: ok, the equality and deep-equality
// comparisons, match, doesNotMatch and ifError, passing and failing. Each
// failure is caught and printed by name, code, operator and the first line of
// its message, with its actual and expected values where they are primitives.
//

import assert from "node:assert"

console.log(Object.keys(assert).join(" "))
console.log(assert.ok.length, assert.equal.length, assert.throws.length, assert.rejects.length)
console.log(typeof assert.Assert, assert.Assert.length, assert.strict.name)

function show(label, run) {
  try {
    run()
    console.log(label, "passed")
  } catch (error) {
    console.log(label, error.name, error.code, error.operator,
      JSON.stringify(error.message.split("\n")[0]), error.generatedMessage)
  }
}

show("assert(true)", () => assert(true))
show("assert()", () => assert())
show("ok(1)", () => assert.ok(1))
show("ok(0)", () => assert.ok(0))
show("ok(false, message)", () => assert.ok(false, "not ok"))
show("equal(1, '1')", () => assert.equal(1, "1"))
show("equal(1, 2)", () => assert.equal(1, 2))
show("notEqual(1, '1')", () => assert.notEqual(1, "1"))
show("strictEqual(NaN, NaN)", () => assert.strictEqual(NaN, NaN))
show("strictEqual(0, -0)", () => assert.strictEqual(0, -0))
show("notStrictEqual(1, 1)", () => assert.notStrictEqual(1, 1))
show("deepEqual({a:1}, {a:'1'})", () => assert.deepEqual({ a: 1 }, { a: "1" }))
show("deepStrictEqual({a:1}, {a:1})", () => assert.deepStrictEqual({ a: 1 }, { a: 1 }))
show("deepStrictEqual({a:1}, {a:'1'})", () => assert.deepStrictEqual({ a: 1 }, { a: "1" }))
show("notDeepEqual({a:1}, {a:1})", () => assert.notDeepEqual({ a: 1 }, { a: 1 }))
show("notDeepStrictEqual(1, 1)", () => assert.notDeepStrictEqual(1, 1))
show("partialDeepStrictEqual", () => assert.partialDeepStrictEqual({ a: 1, b: 2 }, { a: 1 }))
show("partialDeepStrictEqual fail", () => assert.partialDeepStrictEqual({ a: 1 }, { a: 2 }))
show("match", () => assert.match("abc", /b/))
show("match fail", () => assert.match("abc", /z/))
show("doesNotMatch", () => assert.doesNotMatch("abc", /z/))
show("doesNotMatch fail", () => assert.doesNotMatch("abc", /b/))
show("match non-string", () => assert.match(1, /b/))
show("match non-regexp", () => assert.match("abc", "b"))
show("ifError(null)", () => assert.ifError(null))
show("ifError(error)", () => assert.ifError(new TypeError("boom")))
show("ifError(0)", () => assert.ifError(0))
show("equal message function", () => assert.equal(1, 2, (actual, expected) => {
  return "wanted " + expected + " got " + actual
}))
show("equal message number", () => assert.equal(1, 2, 42))
show("strictEqual custom message", () => assert.strictEqual(1, 2, "mine"))
show("equal format message", () => assert.equal(1, 2, "%s %d", "x", 5))
show("equal missing arguments", () => assert.equal(1))
show("ok undefined message", () => assert.ok(false, undefined))
show("match undefined message", () => assert.match("abc", /z/, undefined))
show("match non-string custom", () => assert.match(1, /b/, "mine"))
show("strictEqual same structure", () => assert.strictEqual({ a: 1 }, { a: 1 }))
show("ifError empty message", () => assert.ifError(new TypeError("")))
show("ifError object message", () => assert.ifError({ message: "objmsg" }))
