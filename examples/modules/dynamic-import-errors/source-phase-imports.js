//
// Calls import.source(), the source phase import, which asks for a module's source object
// instead of its namespace. A JavaScript module has none, so the promise rejects with a
// SyntaxError whose code is ERR_SOURCE_PHASE_NOT_DEFINED, and the module never runs: math.js
// prints nothing here. A specifier whose conversion to a string throws rejects with what it threw.
//

console.log("source-phase-imports.js starts")

try {
  await import.source("../dynamic-import/lib/math.js")
  console.log("never printed")
} catch (error) {
  console.log(`import.source() rejected with a ${error.name}, code ${error.code}`)
  console.log(`the message names the module: ${error.message.endsWith("/lib/math.js'")}`)
}

const specifier = {
  toString() {
    throw new Error("the specifier cannot be a string")
  },
}
await import.source(specifier).catch((error) => {
  console.log(`a specifier that cannot be a string: ${error.message}`)
})

//
// `source` is still an ordinary name: this is a default import named source, and the source phase
// import needs a name after `source`.
//
import source from "../dynamic-import/lib/math.js"
console.log(`a default import named source: ${typeof source}`)

console.log("source-phase-imports.js goes on after the rejections")
