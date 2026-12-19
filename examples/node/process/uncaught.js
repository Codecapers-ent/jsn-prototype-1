//
// Uncaught exceptions and unhandled rejections: an 'uncaughtException' listener takes a
// top-level throw and a rejection nothing handled, told where each came from, and the
// program carries on. The capture callbacks take exceptions in place of the listener: the
// primary one takes every exception, and without it the auxiliary ones are asked, last
// added first, and the listener hears what none of them took. It writes to standard error,
// since a listener that wrote to a failing standard output would hear of its own failure.
//

process.on("uncaughtExceptionMonitor", (error, origin) => console.error("monitor", error.message, origin))
process.on("uncaughtException", (error, origin) => console.error("listener", error.message, origin))
process.on("exit", (code) => console.error("exit", code))

console.error(process.hasUncaughtExceptionCaptureCallback())
try {
  process.setUncaughtExceptionCaptureCallback(5)
} catch (error) {
  console.error(error.code, error.message)
}
try {
  process.addUncaughtExceptionCaptureCallback("x")
} catch (error) {
  console.error(error.code, error.message)
}
console.error(
  process.setUncaughtExceptionCaptureCallback.length,
  process.addUncaughtExceptionCaptureCallback.length,
  process.hasUncaughtExceptionCaptureCallback.length,
)

setTimeout(() => {
  process.setUncaughtExceptionCaptureCallback((error) => console.error("captured", error.message))
  console.error(process.hasUncaughtExceptionCaptureCallback())
  try {
    process.setUncaughtExceptionCaptureCallback(() => {})
  } catch (error) {
    console.error(error.code, error.name)
  }
  setTimeout(() => {
    throw new Error("first timer")
  }, 1)
  setTimeout(() => {
    process.setUncaughtExceptionCaptureCallback(null)
    process.addUncaughtExceptionCaptureCallback((error) => {
      console.error("auxiliary", error.message)
      return error.message === "taken"
    })
    setTimeout(() => {
      throw new Error("taken")
    }, 1)
    setTimeout(() => {
      throw new Error("passed on")
    }, 5)
  }, 5)
}, 10)

Promise.reject(new Error("rejected"))
throw new Error("top level")
