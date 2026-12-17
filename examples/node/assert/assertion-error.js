//
// Builds node:assert's AssertionError directly: with a message of its own, with a generated
// message for several operators, with a diff form, and with options node refuses. Each error's
// name, code, message, actual and expected values, operator and generatedMessage are printed,
// with its keys and its one-line form.
//

import { AssertionError } from "node:assert"

function show(label, options) {
  const error = new AssertionError(options)
  console.log(label, error.name, error.code, JSON.stringify(error.message),
    error.actual, error.expected, error.operator, error.generatedMessage, error.diff)
  return error
}

const own = show("message", { message: "my message", actual: 1, expected: 2, operator: "==" })
console.log("keys", Object.keys(own).join(","))
console.log("one line", own.toString(), String(own))
console.log("instanceof", own instanceof AssertionError, own instanceof Error,
  Object.getPrototypeOf(own) === AssertionError.prototype)
console.log("prototype", Object.getOwnPropertyNames(AssertionError.prototype).join(","))

show("empty options", {})
show("generated ==", { actual: 1, expected: 2, operator: "==" })
show("generated strings", { actual: "a", expected: "b", operator: "==" })
show("generated no operator", { actual: 1, expected: 2 })
show("generated fail", { actual: undefined, expected: undefined, operator: "fail" })
show("generated deepEqual", { actual: 1, expected: 2, operator: "deepEqual" })
show("generated notDeepEqual", { actual: 1, expected: 2, operator: "notDeepEqual" })
show("generated deepStrictEqual", { actual: 1, expected: 2, operator: "deepStrictEqual" })
show("generated strictEqual", { actual: "a", expected: "b", operator: "strictEqual" })
show("generated partial", { actual: 1, expected: 2, operator: "partialDeepStrictEqual" })
show("generated notDeepStrictEqual", { actual: 1, expected: 1, operator: "notDeepStrictEqual" })
show("generated notStrictEqual", { actual: 1, expected: 1, operator: "notStrictEqual" })
const objectDiff = new AssertionError(
  { actual: { a: 1 }, expected: { a: 2 }, operator: "deepStrictEqual" })
console.log("generated diff of objects", objectDiff.message.split("\n")[0],
  objectDiff.generatedMessage, objectDiff.operator)
show("message 0", { message: 0 })
show("message empty", { message: "" })
show("message null", { message: null, actual: 1, expected: 2, operator: "==" })
show("message object", { message: { a: 1 } })
show("message symbol", { message: Symbol("s") })
show("diff full", { message: "m", diff: "full" })
show("diff null", { message: "m", diff: null })

class MyAssertionError extends AssertionError {}
const mine = new MyAssertionError({ message: "mine" })
console.log("subclass", mine.name, mine instanceof AssertionError, mine.toString())

for (const options of [undefined, null, "m", 123, []]) {
  try {
    new AssertionError(options)
    console.log("options", String(options), "did not throw")
  } catch (error) {
    console.log("options", String(options), error.name, error.code, error.message)
  }
}

try {
  AssertionError({ message: "m" })
} catch (error) {
  console.log("called without new", error.name, error.message)
}
