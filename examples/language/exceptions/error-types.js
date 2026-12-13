// Triggers each built-in error type and checks its name and prototype chain.
const attempts = [
  ["ReferenceError", () => undefinedVariable + 1],
  ["TypeError", () => null.property],
  ["TypeError", () => (42)()],
  ["TypeError", () => new (() => {})()],
  ["RangeError", () => new Array(-1)],
  ["RangeError", () => (1.5).toFixed(200)],
  ["SyntaxError", () => JSON.parse("{bad json}")],
  ["URIError", () => decodeURIComponent("%")],
  ["TypeError", () => Symbol() + ""],
  ["TypeError", () => BigInt(1) + 1],
]
for (const [expected, attempt] of attempts) {
  try {
    attempt()
    console.log("no error")
  } catch (error) {
    console.log(error.name, error.name === expected, error instanceof Error, error.constructor.name)
  }
}

const errors = [new Error("e"), new TypeError("t"), new RangeError("r"), new EvalError("v"), new AggregateError([new Error("one")], "many")]
for (const error of errors) {
  console.log(`${error.name}: ${error.message}`, error instanceof Error, Object.getPrototypeOf(error) === error.constructor.prototype)
}
console.log("aggregate holds", errors[4].errors.length, "error")
console.log("Error.prototype.name:", Error.prototype.name, TypeError.prototype.name)
