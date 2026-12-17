//
// assert.throws, assert.doesNotThrow, assert.rejects and assert.doesNotReject:
// each matcher kind, a missing throw or rejection, an unwanted throw or
// rejection, the ambiguous string message, and invalid arguments. Failures are
// caught and printed by name, code, operator and message.
//

import assert from "node:assert"

function show(label, run) {
  try {
    run()
    console.log(label, "passed")
  } catch (error) {
    console.log(label, error.name, error.code, error.operator,
      JSON.stringify(error.message), error.generatedMessage)
  }
}

function boom() {
  throw new TypeError("boom")
}

show("throws constructor", () => assert.throws(boom, TypeError))
show("throws wrong constructor", () => assert.throws(boom, RangeError))
show("throws regexp", () => assert.throws(boom, /TypeError: boom/))
show("throws regexp fail", () => assert.throws(boom, /other/))
show("throws validation", () => assert.throws(boom, (error) => error.message === "boom"))
show("throws validation fail", () => assert.throws(boom, function checkIt() { return 1 }))
show("throws object", () => assert.throws(boom, { message: "boom", name: "TypeError" }))
show("throws object regexp value", () => assert.throws(boom, { message: /boo/ }))
show("throws error instance", () => assert.throws(boom, new TypeError("boom")))
show("throws empty object", () => assert.throws(boom, {}))
show("throws missing", () => assert.throws(() => {}))
show("throws missing named", () => assert.throws(() => {}, TypeError))
show("throws missing message", () => assert.throws(() => {}, "wanted a throw"))
show("throws ambiguous", () => assert.throws(boom, "boom"))
show("throws invalid matcher", () => assert.throws(boom, 1))
show("throws invalid block", () => assert.throws(1))
show("doesNotThrow quiet", () => assert.doesNotThrow(() => {}))
show("doesNotThrow unwanted", () => assert.doesNotThrow(boom))
show("doesNotThrow unwanted message", () => assert.doesNotThrow(boom, "quiet please"))
show("doesNotThrow matching", () => assert.doesNotThrow(boom, TypeError))
show("doesNotThrow non-matching rethrows", () => assert.doesNotThrow(boom, RangeError))
show("doesNotThrow object matcher", () => assert.doesNotThrow(boom, { message: "boom" }))

async function showAsync(label, run) {
  try {
    await run()
    console.log(label, "passed")
  } catch (error) {
    console.log(label, error.name, error.code, error.operator,
      JSON.stringify(error.message), error.generatedMessage)
  }
}

await showAsync("rejects constructor", () => assert.rejects(async () => { boom() }, TypeError))
await showAsync("rejects promise", () => assert.rejects(Promise.reject(new TypeError("boom"))))
await showAsync("rejects missing", () => assert.rejects(async () => {}))
await showAsync("rejects invalid input", () => assert.rejects(1))
await showAsync("rejects invalid return", () => assert.rejects(() => 1))
await showAsync("rejects sync throw", () => assert.rejects(() => { boom() }, TypeError))
await showAsync("doesNotReject quiet", () => assert.doesNotReject(async () => {}))
await showAsync("doesNotReject unwanted", () => assert.doesNotReject(async () => { boom() }))
await showAsync("doesNotReject non-matching", () => {
  return assert.doesNotReject(async () => { boom() }, RangeError)
})
console.log("done")
