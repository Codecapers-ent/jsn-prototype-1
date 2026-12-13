//
// Builds a small event emitter whose listeners are anonymous functions. A listener is removed by
// the same function value it was added with, so an anonymous listener has to be kept in a
// variable to be removed. once wraps a listener in another anonymous function.
//

//
// Keeps the listeners of each event name and calls them in the order they were added.
//
class Emitter {
  //
  // The listeners of each event name.
  //
  #listeners = new Map()

  //
  // Adds the listener to the event and returns a function that removes it again.
  //
  on(name, listener) {
    if (!this.#listeners.has(name)) {
      this.#listeners.set(name, [])
    }
    this.#listeners.get(name).push(listener)
    return () => this.off(name, listener)
  }

  //
  // Removes the first listener of the event that is the same function value.
  //
  off(name, listener) {
    const listeners = this.#listeners.get(name) ?? []
    const index = listeners.indexOf(listener)
    if (index !== -1) {
      listeners.splice(index, 1)
    }
  }

  //
  // Adds a listener that removes itself the first time it runs.
  //
  once(name, listener) {
    const remove = this.on(name, (...args) => {
      remove()
      listener(...args)
    })
    return remove
  }

  //
  // Calls each listener of the event with the arguments and returns how many it called.
  //
  emit(name, ...args) {
    const listeners = (this.#listeners.get(name) ?? []).slice()
    listeners.forEach((listener) => listener.apply(this, args))
    return listeners.length
  }
}

const emitter = new Emitter()
const received = []

emitter.on("message", (text) => received.push(`arrow got ${text}`))
emitter.on("message", function (text) {
  received.push(`function got ${text}, this is an Emitter: ${this instanceof Emitter}`)
})
emitter.once("message", (text) => received.push(`once got ${text}`))
const stop = emitter.on("message", (text) => received.push(`removable got ${text}`))

console.log("first emit called", emitter.emit("message", "one"))
console.log(received.splice(0).join("\n"))

stop()
console.log("second emit called", emitter.emit("message", "two"))
console.log(received.splice(0).join("\n"))

emitter.off("message", (text) => received.push(`arrow got ${text}`))
console.log("an equal-looking new arrow removes no listener:", emitter.emit("message", "three"))
received.length = 0

const tally = {}
const count = (name) => () => {
  tally[name] = (tally[name] ?? 0) + 1
}
emitter.on("click", count("left"))
emitter.on("click", count("left"))
emitter.on("key", count("key"))
emitter.emit("click")
emitter.emit("click")
emitter.emit("key")
emitter.emit("missing")
console.log("tally:", JSON.stringify(tally))
