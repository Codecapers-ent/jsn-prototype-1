//
// SuppressedError carries an error that was thrown while another one was being handled: the
// new error and the one it suppressed. DisposableStack makes one when two clean-ups both throw.
//

const plain = new SuppressedError(new Error("closing failed"), new Error("query failed"), "both failed")
console.log(plain.name, plain.message, plain instanceof Error)
console.log(plain.error.message, plain.suppressed.message)
console.log(Object.keys(plain), Object.getOwnPropertyNames(plain).sort())
console.log(SuppressedError.length, Object.getPrototypeOf(SuppressedError) === Error)

const bare = SuppressedError(1, 2)
console.log(bare.error, bare.suppressed, bare.message === "", "message" in bare)

const stack = new DisposableStack()
stack.defer(() => {
  throw new Error("first clean-up")
})
stack.defer(() => {
  throw new Error("second clean-up")
})
try {
  stack.dispose()
} catch (error) {
  console.log(error.name, error.message)
  console.log(error.error.message, error.suppressed.message)
}

const shown = new SuppressedError("new", "old", "shown")
shown.stack = "SuppressedError: shown"
console.log(shown)
