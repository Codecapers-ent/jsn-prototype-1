//
// Symbol.matchAll is a well-known symbol that String.prototype.matchAll looks up on its argument,
// Symbol.prototype[Symbol.toPrimitive] returns the symbol held by a symbol or a Symbol wrapper,
// and Symbol.prototype.description is a getter that returns a symbol's description or undefined.
//

console.log(typeof Symbol.matchAll, Symbol.matchAll.toString(), Symbol.matchAll.description)
console.log(Symbol.for("Symbol.matchAll") === Symbol.matchAll)
console.log(typeof RegExp.prototype[Symbol.matchAll])
const matcher = {
  [Symbol.matchAll](text) {
    return ["matched " + text][Symbol.iterator]()
  },
}
console.log([..."abc".matchAll(matcher)].join(","))

const sym = Symbol("key")
const toPrimitive = Symbol.prototype[Symbol.toPrimitive]
console.log(typeof toPrimitive, toPrimitive.name, toPrimitive.length)
console.log(toPrimitive.call(sym) === sym)
console.log(toPrimitive.call(Object(sym)) === sym)
console.log(Object(sym)[Symbol.toPrimitive]("number") === sym)
const toPrimitiveDescriptor = Object.getOwnPropertyDescriptor(Symbol.prototype, Symbol.toPrimitive)
console.log(toPrimitiveDescriptor.writable, toPrimitiveDescriptor.configurable)
try {
  toPrimitive.call("key")
} catch (error) {
  console.log(error.constructor.name)
}

console.log(sym.description, Symbol("").description)
console.log(Symbol().description, Symbol(undefined).description)
console.log(Symbol(42).description, Object(Symbol("boxed")).description)
console.log(Symbol.for("registered").description, Symbol.iterator.description)
const descriptionGetter = Object.getOwnPropertyDescriptor(Symbol.prototype, "description").get
try {
  descriptionGetter.call({})
} catch (error) {
  console.log(error.constructor.name)
}
