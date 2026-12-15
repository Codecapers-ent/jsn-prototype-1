// unique symbol types and well-known symbols
//
// Symbols: `unique symbol` is erased; the symbols are created at run time as usual.

const key: unique symbol = Symbol("key")
class Tagged {
  [key] = "tagged";
  get [Symbol.toStringTag](): string {
    return "Tagged"
  }
}

const tagged = new Tagged()
console.log(tagged[key], String(tagged), key.description)
