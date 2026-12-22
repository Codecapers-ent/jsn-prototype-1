//
// Loads modules with import() and import attributes, the second argument. The argument and its
// `with` value must be objects and every attribute value a string, which the engine checks before
// the module is looked up. node's loader then checks the attributes when it first loads a module:
// a JSON module needs `with: { type: "json" }`, a JavaScript module takes no type, a type node does
// not support and any attribute other than `type` are errors. A module the loader has already
// loaded under the same type is not checked again. Each error rejects the promise with a TypeError,
// whose message and code the program prints, and the right attributes still load the module.
//

import "./data/loaded.js"

console.log("import-attribute-errors.js starts")

//
// Waits for the import() promise and prints the error it rejected with, or the module's value when
// it loaded.
//
async function report(description, promise) {
  try {
    const namespace = await promise
    const value = namespace.default === undefined ? namespace.name : namespace.default.value
    console.log(`${description}: loaded, value ${value}`)
  } catch (error) {
    console.log(`${description}: rejected with a ${error.name}, ${error.code}: ${error.message}`)
  }
}

await report("JSON without an import attribute", import("./data/value.json"))
await report(
  "an unsupported type",
  import("./data/value.json", { with: { type: "css" } }),
)
await report("options that are a number", import("./data/value.json", 1))
await report("options that are null", import("./data/plain.js", null))
await report(
  "a with value that is a string",
  import("./data/value.json", { with: "json" }),
)
await report(
  "an attribute value that is not a string",
  import("./data/value.json", { with: { type: 1 } }),
)
await report(
  "a type for a JavaScript module",
  import("./data/plain.js", { with: { type: "json" } }),
)
await report(
  "the type javascript",
  import("./data/plain.js", { with: { type: "javascript" } }),
)
await report(
  "an attribute other than type",
  import("./data/checked.js", { with: { mode: "fast" } }),
)
await report(
  "the same attribute for a module already loaded",
  import("./data/loaded.js", { with: { mode: "fast" } }),
)
await report(
  "a type for a built-in module",
  import("node:path", { with: { type: "json" } }),
)
await report(
  "JSON with type json",
  import("./data/value.json", { with: { type: "json" } }),
)
await report(
  "JSON again without a type",
  import("./data/value.json"),
)
await report(
  "a source phase import of JSON",
  import.source("./data/value.json"),
)
await report("no options", import("./data/plain.js", undefined))
await report("an empty options object", import("./data/plain.js", {}))

//
// The engine reads the attributes in order: the `with` property, every key, then each value.
//
const steps = []
const attributes = new Proxy(
  {},
  {
    ownKeys() {
      steps.push("ownKeys")
      return ["type", "mode", Symbol.iterator]
    },
    getOwnPropertyDescriptor(target, key) {
      steps.push(`describe ${String(key)}`)
      return { configurable: true, enumerable: key !== "mode", value: "x" }
    },
    get(target, key) {
      steps.push(`get ${String(key)}`)
      return 1
    },
  },
)
const options = {
  get with() {
    steps.push("with")
    return attributes
  },
}
await report("attributes read through a proxy", import("./data/plain.js", options))
console.log(steps.join(", "))

const thrown = new RangeError("the with getter threw")
await report(
  "a with getter that throws",
  import("./data/plain.js", {
    get with() {
      throw thrown
    },
  }),
)
