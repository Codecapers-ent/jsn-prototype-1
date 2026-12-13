// Extends Array, Map and Error, so instances keep the built-in behaviour and gain new methods.
class Stack extends Array {
  peek() {
    return this[this.length - 1]
  }
  get isEmpty() {
    return this.length === 0
  }
}
const stack = new Stack()
stack.push(1, 2, 3)
console.log(stack.peek(), stack.length, stack.isEmpty, Array.isArray(stack))
const doubled = stack.map(value => value * 2)
console.log("map returns a Stack too:", doubled instanceof Stack, doubled.peek())

class DefaultMap extends Map {
  constructor(makeDefault) {
    super()
    this.makeDefault = makeDefault
  }
  get(key) {
    if (!this.has(key)) {
      this.set(key, this.makeDefault())
    }
    return super.get(key)
  }
}
const groups = new DefaultMap(() => [])
for (const word of ["apple", "avocado", "banana", "blueberry", "cherry"]) {
  groups.get(word[0]).push(word)
}
for (const [letter, words] of groups) {
  console.log(letter, words.join(" "))
}

class HttpError extends Error {
  constructor(status, message) {
    super(message)
    this.status = status
  }
  get name() {
    return `HttpError ${this.status}`
  }
}
const error = new HttpError(503, "service unavailable")
console.log(String(error), error instanceof HttpError, error instanceof Error)
