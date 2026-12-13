//
// Loads a JSON module with import() and wrong import attributes. A JSON module needs
// `with: { type: "json" }`, a type the host does not support is an error, and the options argument
// and its `with` value must be objects. Each mistake rejects the promise with a TypeError, and the
// right attributes still load the module.
//

console.log("import-attribute-errors.js starts")

//
// Waits for the import() promise and prints the name of the error it rejected with, or the module's
// value when it loaded.
//
async function report(description, promise) {
  try {
    const namespace = await promise
    console.log(`${description}: loaded, value ${namespace.default.value}`)
  } catch (error) {
    console.log(`${description}: rejected with a ${error.name}`)
  }
}

await report("JSON without an import attribute", import("./data/value.json"))
await report(
  "an unsupported type",
  import("./data/value.json", { with: { type: "css" } }),
)
await report("options that are a number", import("./data/value.json", 1))
await report(
  "a with value that is a string",
  import("./data/value.json", { with: "json" }),
)
await report(
  "an attribute value that is not a string",
  import("./data/value.json", { with: { type: 1 } }),
)
await report(
  "JSON with type json",
  import("./data/value.json", { with: { type: "json" } }),
)
