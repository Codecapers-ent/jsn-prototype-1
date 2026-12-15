// Behaviour: assert
//
// Passing assertions are silent, and failing ones throw an AssertionError with a code.
//

import assert from "node:assert/strict"

assert.equal(1, 1)
assert.deepEqual({ a: [1, 2] }, { a: [1, 2] })
assert.throws(() => {
  throw new TypeError("bad")
}, TypeError)
try {
  assert.equal(1, 2)
} catch (error) {
  console.log(error.name, error.code, error.actual, error.expected)
}
await assert.rejects(Promise.reject(new Error("no")), /no/)
console.log("done")
