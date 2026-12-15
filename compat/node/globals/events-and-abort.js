// Behaviour: EventTarget, Event and AbortController
//
// Dispatches an event to listeners, and aborts a signal with a reason.
//

const target = new EventTarget()
target.addEventListener("ping", event => console.log("got", event.type, event.detail))
target.dispatchEvent(new CustomEvent("ping", { detail: 42 }))
const controller = new AbortController()
controller.signal.addEventListener("abort", () => console.log("aborted", controller.signal.reason))
controller.abort("stop")
console.log(controller.signal.aborted, AbortSignal.abort().aborted)
