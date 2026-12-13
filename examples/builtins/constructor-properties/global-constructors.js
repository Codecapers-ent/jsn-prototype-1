//
// The data properties of every ECMAScript 2025 global constructor: its length (the number of
// parameters the specification lists), its name, and the flags of its prototype property, which
// is neither writable, enumerable nor configurable. Proxy has no prototype property.
//

function flags(descriptor) {
  return [
    descriptor.writable ? "writable" : "read-only",
    descriptor.enumerable ? "enumerable" : "hidden",
    descriptor.configurable ? "configurable" : "fixed",
  ].join(" ")
}

function describe(constructor) {
  const descriptor = Object.getOwnPropertyDescriptor(constructor, "prototype")
  const prototype = descriptor === undefined ? "no prototype" : flags(descriptor)
  console.log(`${constructor.name} length ${constructor.length}: ${prototype}`)
}

const constructors = [
  Object, Function, Array, String, Number, Boolean, Symbol, BigInt, Date, RegExp,
  Error, EvalError, RangeError, ReferenceError, SyntaxError, TypeError, URIError, AggregateError,
  Map, Set, WeakMap, WeakSet, WeakRef, FinalizationRegistry, Promise, Proxy,
  ArrayBuffer, SharedArrayBuffer, DataView,
  Int8Array, Uint8Array, Uint8ClampedArray, Int16Array, Uint16Array, Int32Array, Uint32Array,
  Float32Array, Float64Array, BigInt64Array, BigUint64Array,
  Iterator,
]
for (const constructor of constructors) describe(constructor)

const lengthFlags = Object.getOwnPropertyDescriptor(Array, "length")
const nameFlags = Object.getOwnPropertyDescriptor(Array, "name")
console.log("length:", flags(lengthFlags), "name:", flags(nameFlags))
console.log(Object.hasOwn(Proxy, "prototype"), Proxy.prototype)
