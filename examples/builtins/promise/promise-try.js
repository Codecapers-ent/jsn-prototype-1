//
// Promise.try, added in ES2025, calls a function at once and wraps its result, its returned
// promise or its thrown error in a promise. Node v22 lacks Promise.try, so node v24 printed the
// .out file.
//

const fromValue = Promise.try(() => "plain value")
const fromThrow = Promise.try(() => {
  throw new Error("thrown synchronously")
})
const fromPromise = Promise.try(async (a, b) => a + b, 2, 3)

console.log("called at once:")
Promise.try(() => console.log("inside the callback"))
console.log("after Promise.try")

console.log(await fromValue)
try {
  await fromThrow
} catch (error) {
  console.log("rejected: " + error.message)
}
console.log(await fromPromise)
