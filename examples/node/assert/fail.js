//
// Fails on purpose with node:assert's fail: with no message, with a message of several kinds,
// with an Error, and with arguments after the message, which node ignores. Each failure is
// caught and its AssertionError printed: its name, code, message, actual and expected values,
// operator, and whether its message was generated.
//

import assert, { AssertionError, fail } from "node:assert"
import assertBare from "assert"

console.log(typeof assert, assert.name, assert.length, assert === assertBare)
console.log(assert.AssertionError === AssertionError, assert.fail === fail)
console.log(fail.name, fail.length, AssertionError.name, AssertionError.length)

function show(label, run) {
  try {
    run()
    console.log(label, "did not throw")
  } catch (error) {
    console.log(label, error.name, error.code, JSON.stringify(error.message),
      error.actual, error.expected, error.operator, error.generatedMessage, error.diff,
      error instanceof AssertionError, error instanceof Error)
  }
}

show("fail()", () => fail())
show("fail(undefined)", () => fail(undefined))
show("fail(message)", () => fail("it broke"))
show("fail(empty)", () => fail(""))
show("fail(0)", () => fail(0))
show("fail(123)", () => fail(123))
show("fail(null)", () => fail(null))
show("fail(true)", () => fail(true))
show("fail(false)", () => fail(false))
show("fail(NaN)", () => fail(NaN))
show("fail(object)", () => fail({ a: 1 }))
show("fail(array)", () => fail([1, 2]))
show("fail(symbol)", () => fail(Symbol("s")))
show("fail(bigint)", () => fail(1n))
show("fail(regexp)", () => fail(/re/g))
show("fail(toString)", () => fail({ toString() { return "custom text" } }))
show("fail(extra arguments)", () => fail(1, 2, "message", "=="))
show("assert.fail(message)", () => assert.fail("through assert"))

const boom = new TypeError("boom")
try {
  fail(boom)
} catch (error) {
  console.log("fail(error) throws it as it is", error === boom, error.name, error.message)
}
