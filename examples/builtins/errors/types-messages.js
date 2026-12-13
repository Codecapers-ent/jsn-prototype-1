//
// The built-in error types: each has its own name and prototype chain to Error, a message, and a
// toString that joins the two. The first line of stack is the same text.
//

for (const Type of [
  Error,
  TypeError,
  RangeError,
  SyntaxError,
  ReferenceError,
  EvalError,
  URIError,
]) {
  const error = new Type("something went wrong")
  console.log(
    error.name,
    error instanceof Type,
    error instanceof Error,
    Object.getPrototypeOf(Type) === (Type === Error ? Function.prototype : Error),
  )
  console.log(String(error), "|", error.stack.split("\n")[0])
}
console.log(
  String(new Error()),
  JSON.stringify(new Error().message),
  String(new Error(undefined)),
  String(new Error(42)),
)
console.log(Error("called without new") instanceof Error, Object.keys(new Error("x")).length)
console.log(
  Object.prototype.hasOwnProperty.call(new Error("x"), "message"),
  Object.prototype.hasOwnProperty.call(new Error(), "message"),
)
console.log(Error.prototype.name, JSON.stringify(Error.prototype.message), TypeError.prototype.name)
console.log(Error.prototype.toString.call({ name: "Custom", message: "plain object" }))
console.log(
  Error.prototype.toString.call({}),
  Error.prototype.toString.call({ name: "", message: "only message" }),
)

const descriptor = Object.getOwnPropertyDescriptor(new Error("m"), "message")
console.log(descriptor.enumerable, descriptor.writable, descriptor.configurable)
