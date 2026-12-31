//
// Loads with import() modules whose own static imports have import attributes node's loader
// refuses. None of them runs, and each promise rejects with the loader's error for the attributes.
// The modules the loader got before the failure stay loaded, so an import() of one of them takes an
// attribute the loader would refuse for a new module, as it does for the modules a module that
// failed to link imports. A static import goes by the same rule, so the module that failed for it
// loads once an import() has loaded what it imports.
//

console.log("static-attribute-failures.js starts")

//
// Waits for the import() promise and prints the error it rejected with, or that it loaded.
//
async function report(description, promise) {
  try {
    await promise
    console.log(`${description}: loaded`)
  } catch (error) {
    console.log(`${description}: rejected with a ${error.name}, ${error.code}: ${error.message}`)
  }
}

const extra = { with: { mode: "fast" } }
await report("a module not loaded yet", import("../link-errors/lib/second-source.js", extra))
await report("JSON without a type", import("../link-errors/static-json-without-type.js"))
await report("the module imported before it", import("../link-errors/lib/second-source.js", extra))
await report("an attribute other than type", import("../link-errors/static-other-attribute.js"))
await report("a type for JavaScript", import("../link-errors/static-type-for-javascript.js"))
await report("the module it names", import("../link-errors/lib/first-source.js", extra))
try {
  await import("../link-errors/missing-export.js")
} catch (error) {
  console.log(`a module that fails to link: ${error.name}`)
}
await report("the module it imports", import("../link-errors/lib/exports-one-name.js", extra))

await report("a static import with an extra attribute", import("../link-errors/lib/extra-attribute.js"))
await report("a module on the way to it", import("../link-errors/lib/imports-extra-attribute.js"))
await report("the module they import", import("../link-errors/lib/loaded-first.js"))
await report("the module on the way after that", import("../link-errors/lib/imports-extra-attribute.js"))
await report("the static import after that", import("../link-errors/lib/extra-attribute.js"))

console.log("static-attribute-failures.js ends")
