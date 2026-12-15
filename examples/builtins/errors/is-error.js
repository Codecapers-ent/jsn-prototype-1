//
// Error.isError tells real errors, made by an error constructor or thrown by the runtime, from
// objects that only look like one, whatever their prototype says.
//

class HttpError extends Error {}

let thrown
try {
  null.property
} catch (error) {
  thrown = error
}
const fake = Object.create(Error.prototype)
const moved = Object.setPrototypeOf(new RangeError("x"), null)

console.log(Error.isError(new Error("a")), Error.isError(new TypeError("b")))
console.log(Error.isError(new HttpError("c")), Error.isError(thrown))
console.log(Error.isError(new AggregateError([], "d")), Error.isError(moved))
console.log(Error.isError(fake), fake instanceof Error)
console.log(Error.isError({ name: "Error", message: "e" }), Error.isError("Error"))
console.log(Error.isError(new Proxy(new Error("f"), {})), Error.isError())
console.log(Error.isError.length, Error.isError.name)
