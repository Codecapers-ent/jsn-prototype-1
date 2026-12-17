//
// ErrorEvent, MessageEvent and CloseEvent: Event subclasses whose fields come from the
// options object, with the defaults node gives.
//

const error = new ErrorEvent("error", {
  message: "it broke",
  filename: "app.js",
  lineno: 12,
  colno: 3,
  error: new RangeError("out of range"),
})
console.log(error.type, error.message, error.filename, error.lineno, error.colno)
console.log(error.error.constructor.name, error instanceof Event, error.bubbles)
const bareError = new ErrorEvent("error")
console.log(bareError.message, bareError.filename, bareError.lineno, bareError.error)
const message = new MessageEvent("message", {
  data: { answer: 42 },
  origin: "https://example.com",
  lastEventId: "7",
})
console.log(message.type, message.data.answer, message.origin, message.lastEventId)
console.log(message.source, message.ports.length, Object.isFrozen(message.ports))
const bareMessage = new MessageEvent("message")
console.log(bareMessage.data, bareMessage.origin, bareMessage.ports.length)
const close = new CloseEvent("close", { wasClean: true, code: 1000, reason: "done" })
console.log(close.type, close.wasClean, close.code, close.reason, close instanceof Event)
const bareClose = new CloseEvent("close")
console.log(bareClose.wasClean, bareClose.code, bareClose.reason)
console.log(Object.prototype.toString.call(error), Object.prototype.toString.call(message))
console.log(Object.prototype.toString.call(close))
const target = new EventTarget()
target.addEventListener("message", (event) => console.log("heard", event.data.answer))
target.dispatchEvent(message)
