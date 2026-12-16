//
// process.emitWarning: the warning reaches 'warning' listeners on the next tick, as an Error with
// the type as its name. node's own listener, which writes it on standard error with the
// process's id, is taken off first, since the id differs from run to run.
//

console.log(process.listenerCount("warning"))
process.removeAllListeners("warning")
process.on("warning", warning => console.log("heard", warning.name, warning.code, warning.message, warning.detail))
process.emitWarning("something odd")
process.emitWarning("old thing", "DeprecationWarning", "DEP9999")
process.emitWarning("with detail", { type: "CustomWarning", code: "C1", detail: "more about it" })
const error = new RangeError("an error as it is")
process.emitWarning(error)
console.log("after emitting")
try {
  process.emitWarning(42)
} catch (error) {
  console.log(error.code)
}
