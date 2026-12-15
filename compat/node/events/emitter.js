// Behaviour: EventEmitter
//
// Emits events to listeners in order, once-listeners, and an error event without a listener.
//

import { EventEmitter, once } from "node:events"

const emitter = new EventEmitter()
emitter.on("data", value => console.log("first", value))
emitter.prependListener("data", value => console.log("prepended", value))
emitter.once("data", value => console.log("once", value))
emitter.emit("data", 1)
emitter.emit("data", 2)
console.log(emitter.listenerCount("data"), emitter.eventNames().join(","))
try {
  emitter.emit("error", new Error("unhandled"))
} catch (error) {
  console.log("threw", error.message)
}
setTimeout(() => emitter.emit("ready", "now"), 1)
console.log("awaited", (await once(emitter, "ready"))[0])
