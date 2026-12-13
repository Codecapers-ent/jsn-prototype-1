// Implements a small event emitter with on, once, off, wildcard listeners and error handling.
class EventEmitter {
  #listeners = new Map()

  on(event, listener) {
    if (!this.#listeners.has(event)) {
      this.#listeners.set(event, [])
    }
    this.#listeners.get(event).push(listener)
    return () => this.off(event, listener)
  }

  once(event, listener) {
    const wrapper = (...args) => {
      this.off(event, wrapper)
      listener.apply(this, args)
    }
    wrapper.original = listener
    return this.on(event, wrapper)
  }

  off(event, listener) {
    const listeners = this.#listeners.get(event)
    if (!listeners) {
      return false
    }
    const index = listeners.findIndex(candidate => candidate === listener || candidate.original === listener)
    if (index === -1) {
      return false
    }
    listeners.splice(index, 1)
    return true
  }

  emit(event, ...args) {
    const listeners = [...(this.#listeners.get(event) ?? []), ...(this.#listeners.get("*") ?? [])]
    if (event === "error" && listeners.length === 0) {
      throw args[0]
    }
    for (const listener of listeners) {
      try {
        listener.call(this, ...args)
      } catch (error) {
        if (event === "error") {
          throw error
        }
        this.emit("error", error)
      }
    }
    return listeners.length > 0
  }

  listenerCount(event) {
    return this.#listeners.get(event)?.length ?? 0
  }
}

class Thermostat extends EventEmitter {
  #temperature = 20
  set temperature(value) {
    const previous = this.#temperature
    this.#temperature = value
    this.emit("change", previous, value)
    if (value > 30) {
      this.emit("alarm", `too hot: ${value}`)
    }
  }
}

const thermostat = new Thermostat()
const stopLogging = thermostat.on("change", (from, to) => console.log(`changed from ${from} to ${to}`))
thermostat.once("alarm", message => console.log("ALARM (only once):", message))
thermostat.on("*", function (...args) {
  console.log("  wildcard saw", args.length, "arguments, this is the emitter:", this === thermostat)
})
thermostat.on("error", error => console.log("error listener caught:", error.message))

thermostat.temperature = 25
thermostat.temperature = 35
thermostat.temperature = 40
stopLogging()
thermostat.temperature = 18
console.log("change listeners left:", thermostat.listenerCount("change"))

thermostat.on("change", () => {
  throw new Error("listener failed")
})
thermostat.temperature = 19

const bare = new EventEmitter()
console.log("emit with no listeners:", bare.emit("nothing"))
try {
  bare.emit("error", new Error("unhandled error event"))
} catch (error) {
  console.log("an error event with no listener throws:", error.message)
}
const handler = () => {}
bare.once("ready", handler)
console.log("off removes a once listener by its original function:", bare.off("ready", handler), bare.listenerCount("ready"))
