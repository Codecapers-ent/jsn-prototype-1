// Dynamic import()
//
// import() gives the same namespace as a static import, and rejects for a module that does not
// exist.
//

import * as staticNamespace from "./lib.js"

const dynamicNamespace = await import("./lib.js")
console.log(dynamicNamespace === staticNamespace, dynamicNamespace.value)
const specifier = "./li" + "b.js"
console.log((await import(specifier)).value)
try {
  await import("./missing.js")
} catch (error) {
  console.log("rejected", error instanceof Error)
}
