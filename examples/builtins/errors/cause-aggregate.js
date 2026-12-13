//
// The cause option records the error that led to another, and AggregateError carries a list of
// errors, as Promise.any produces.
//

function readConfig() {
  try {
    JSON.parse("{broken")
  } catch (error) {
    throw new Error("config unreadable", { cause: error })
  }
}
try {
  readConfig()
} catch (error) {
  console.log(error.message, "<-", error.cause.constructor.name)
  console.log(
    Object.hasOwn(error, "cause"),
    Object.hasOwn(new Error("x"), "cause"),
    Object.hasOwn(new Error("x", {}), "cause"),
  )
}
console.log(
  new Error("x", { cause: undefined }).cause,
  Object.hasOwn(new Error("x", { cause: undefined }), "cause"),
)
console.log(new RangeError("y", { cause: "a string" }).cause)

const aggregate = new AggregateError(
  [new Error("first"), new TypeError("second"), "not an error"],
  "several failures",
  { cause: 0 },
)
console.log(aggregate.name, aggregate.message, aggregate.errors.length, aggregate.cause)
console.log(aggregate.errors.map((error) => String(error)).join(" / "))
console.log(aggregate instanceof Error, String(aggregate), Array.isArray(aggregate.errors))
console.log(
  new AggregateError(new Set([1, 2])).errors.join(","),
  JSON.stringify(new AggregateError([]).message),
)
try {
  new AggregateError(5)
} catch (error) {
  console.log(error.constructor.name)
}
