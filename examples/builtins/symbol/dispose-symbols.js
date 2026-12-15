//
// Symbol.dispose and Symbol.asyncDispose name the methods that release a resource, which
// DisposableStack, AsyncDisposableStack and iterators use.
//

console.log(typeof Symbol.dispose, typeof Symbol.asyncDispose)
console.log(Symbol.dispose.description, Symbol.asyncDispose.toString())
console.log(Symbol.dispose === Symbol.for("Symbol.dispose"), Symbol.keyFor(Symbol.dispose))
console.log(Object.getOwnPropertyDescriptor(Symbol, "dispose"))
console.log(Object.getOwnPropertyNames(Symbol).slice(-3))

const handle = {
  open: true,
  [Symbol.dispose]() {
    this.open = false
  },
}
handle[Symbol.dispose]()
console.log(handle.open, Object.getOwnPropertySymbols(handle))
