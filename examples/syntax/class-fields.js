// Class fields, private names, static blocks, private methods and accessors, and `#name in`.
class Counter {
  count = 0
  label
  "quoted field" = 1
  42 = "number name"
  [computed] = 2
  static instances = 0
  static #secret = "hidden"
  #value = 1
  #other
  static {
    Counter.instances = 0
  }
  static {}
  #increment() { this.#value++ }
  get #current() { return this.#value }
  set #current(value) { this.#value = value }
  static #make() { return new Counter() }
  *#steps() {}
  async #load() {}
  async *#stream() {}
  static get #config() { return Counter.#secret }
  has(object) { return #value in object }
  read(other) { return other.#value + this.#current }
  arrow = () => this.#value
  self = this
  fieldWithNewTarget = new.target
  [Symbol.toStringTag] = "Counter"
  static async = 1
  get = 2
  set = 3
  static = 4
  accessor = 5
}
class Ordering {
  a = 1;
  b = 2
  ["c"] = 3;
  *d() {}
  e
  static f
}
