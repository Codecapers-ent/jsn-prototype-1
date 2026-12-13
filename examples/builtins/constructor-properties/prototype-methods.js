//
// The length and name of a few prototype methods of each constructor. A method's length counts the
// parameters before the first optional one, and a getter's name starts with "get ".
//

function show(label, target, keys) {
  const parts = keys.map((key) => {
    const descriptor = Object.getOwnPropertyDescriptor(target, key)
    const method = descriptor.value ?? descriptor.get
    return `${method.name}/${method.length}`
  })
  console.log(`${label}: ${parts.join(" ")}`)
}

const TypedArray = Object.getPrototypeOf(Int8Array)
const generatorPrototype = Object.getPrototypeOf(function* () {}).prototype
const asyncGeneratorPrototype = Object.getPrototypeOf(async function* () {}).prototype

show("Object", Object.prototype, ["hasOwnProperty", "isPrototypeOf", "toString", "valueOf"])
show("Object statics", Object, ["assign", "create", "defineProperty", "entries", "groupBy"])
show("Function", Function.prototype, ["apply", "bind", "call", "toString"])
show("Array", Array.prototype, ["concat", "push", "slice", "splice", "reduce", "indexOf", "with"])
show("Array statics", Array, ["from", "of", "isArray"])
show("String", String.prototype, ["at", "charAt", "concat", "padStart", "replace", "slice", "split"])
show("Number", Number.prototype, ["toFixed", "toPrecision", "toString"])
show("Boolean", Boolean.prototype, ["toString", "valueOf"])
show("Symbol", Symbol.prototype, ["toString", "description"])
show("BigInt", BigInt.prototype, ["toString", "toLocaleString"])
show("BigInt statics", BigInt, ["asIntN", "asUintN"])
show("Date", Date.prototype, ["getTime", "setUTCFullYear", "setUTCHours", "toISOString"])
show("Date statics", Date, ["UTC", "now", "parse"])
show("RegExp", RegExp.prototype, ["exec", "test", "flags", "source"])
show("Error", Error.prototype, ["toString"])
show("Map", Map.prototype, ["get", "set", "has", "delete", "forEach", "size"])
show("Set", Set.prototype, ["add", "union", "isSubsetOf", "size"])
show("WeakMap", WeakMap.prototype, ["get", "set", "has", "delete"])
show("WeakSet", WeakSet.prototype, ["add", "has", "delete"])
show("WeakRef", WeakRef.prototype, ["deref"])
show("FinalizationRegistry", FinalizationRegistry.prototype, ["register", "unregister"])
show("Promise", Promise.prototype, ["then", "catch", "finally"])
show("Promise statics", Promise, ["all", "race", "resolve", "withResolvers"])
show("Proxy statics", Proxy, ["revocable"])
show("ArrayBuffer", ArrayBuffer.prototype, ["slice", "resize", "byteLength", "transfer"])
show("SharedArrayBuffer", SharedArrayBuffer.prototype, ["slice", "grow", "byteLength"])
show("DataView", DataView.prototype, ["getInt8", "setInt8", "getFloat64", "setFloat64", "buffer"])
show("%TypedArray%", TypedArray.prototype, ["set", "subarray", "fill", "length", "buffer"])
show("%TypedArray% statics", TypedArray, ["from", "of"])
show("Iterator", Iterator.prototype, ["map", "filter", "take", "reduce", "toArray"])
show("Iterator statics", Iterator, ["from"])
show("Generator", generatorPrototype, ["next", "return", "throw"])
show("AsyncGenerator", asyncGeneratorPrototype, ["next", "return", "throw"])
