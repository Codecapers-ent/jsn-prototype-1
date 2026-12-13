//
// globalThis is the global object. It holds the built-in constructors and functions, and the
// global names undefined, NaN and Infinity, which cannot be changed. Module-level declarations stay
// in the module and do not become properties of it.
//

console.log(typeof globalThis, globalThis === globalThis.globalThis)
console.log(globalThis.Array === Array, globalThis.Math === Math, globalThis.parseInt === parseInt)

const moduleConstant = 1
var moduleVariable = 2
function moduleFunction() {}
console.log(
  "moduleConstant" in globalThis,
  "moduleVariable" in globalThis,
  "moduleFunction" in globalThis,
)

globalThis.sharedValue = "set on globalThis"
console.log(sharedValue, typeof sharedValue)
delete globalThis.sharedValue
console.log(typeof sharedValue)

for (const name of ["undefined", "NaN", "Infinity"]) {
  const descriptor = Object.getOwnPropertyDescriptor(globalThis, name)
  console.log(name, descriptor.writable, descriptor.enumerable, descriptor.configurable)
}
try {
  globalThis.undefined = 1
} catch (error) {
  console.log("assign to undefined: " + error.constructor.name)
}
try {
  NaN = 1
} catch (error) {
  console.log("assign to NaN: " + error.constructor.name)
}

const builtins = [
  "Object",
  "Function",
  "Array",
  "String",
  "Number",
  "Boolean",
  "Symbol",
  "BigInt",
  "Math",
  "JSON",
  "Reflect",
  "Proxy",
  "Promise",
  "Map",
  "Set",
  "WeakMap",
  "WeakSet",
  "WeakRef",
  "FinalizationRegistry",
  "Date",
  "RegExp",
  "Error",
  "AggregateError",
  "ArrayBuffer",
  "SharedArrayBuffer",
  "DataView",
  "Atomics",
  "Int8Array",
  "Uint8Array",
  "BigInt64Array",
  "Iterator",
  "eval",
  "isFinite",
  "isNaN",
  "parseFloat",
  "encodeURI",
  "encodeURIComponent",
  "decodeURI",
  "decodeURIComponent",
]
console.log(
  builtins.filter((name) => !(name in globalThis)).length,
  builtins
    .map((name) => typeof globalThis[name])
    .filter((type) => type !== "function")
    .join(","),
)
const descriptor = Object.getOwnPropertyDescriptor(globalThis, "Array")
console.log(descriptor.writable, descriptor.enumerable, descriptor.configurable)
console.log(typeof undefined, void 0 === undefined, typeof undeclaredName)
