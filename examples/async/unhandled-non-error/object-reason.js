//
// Rejects a promise with a plain object, not an Error, from an async function, and never handles
// the rejection. The program prints the lines before the throw, then ends with exit code 1, and
// node's message on standard error shows the reason as #<Object>.
//

async function failWithObject() {
  console.log("the async function starts")
  await null
  console.log("the async function throws a plain object")
  throw { code: 42, detail: "not an Error" }
}

failWithObject()
console.log("the caller goes on without a handler")
