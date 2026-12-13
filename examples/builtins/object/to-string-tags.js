//
// Object.prototype.toString returns "[object Tag]", with the tag taken from the built-in kind of
// value or from Symbol.toStringTag.
//

const toString = Object.prototype.toString
const values = [
  undefined,
  null,
  1,
  "s",
  true,
  1n,
  Symbol("x"),
  [],
  {},
  function () {},
  async function () {},
  function* () {},
  new Date(0),
  /x/,
  new Error("e"),
  new Map(),
  new Set(),
  new WeakMap(),
  new WeakSet(),
  Promise.resolve(),
  new ArrayBuffer(1),
  new DataView(new ArrayBuffer(1)),
  new Uint8Array(1),
  new Float64Array(1),
  new BigInt64Array(1),
  JSON,
  Math,
  Reflect,
  globalThis.Atomics,
  [][Symbol.iterator](),
  new Map().entries(),
  "x"[Symbol.iterator](),
  (function* () {})(),
  new Proxy([], {}),
  new Proxy({}, {}),
  new Boolean(false),
  new Number(2),
  new String("s"),
  Object(Symbol("boxed")),
  Object(1n),
]
for (const value of values) {
  console.log(toString.call(value))
}

function argumentsTag() {
  return toString.call(arguments)
}
console.log(argumentsTag())

class Tagged {
  get [Symbol.toStringTag]() {
    return "Custom"
  }
}
console.log(toString.call(new Tagged()), String(new Tagged()))
console.log(`${{ [Symbol.toStringTag]: "Literal" }}`)
console.log(toString.call(Object.assign([], { [Symbol.toStringTag]: "NotArray" })))
