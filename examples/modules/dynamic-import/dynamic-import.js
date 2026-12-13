//
// Loads modules with import() of literal paths: awaited, with then, more than once, from inside a
// function, and of a module that throws. Each import() resolves to the module's namespace once the
// module has run, and a module runs once however many times it is imported.
//

import * as staticMath from "./lib/math.js"

console.log("dynamic-import.js starts")

const math = await import("./lib/math.js")
console.log(`awaited import(): square(7) = ${math.square(7)}`)
console.log(`the default export is on the namespace: ${math.default}`)
console.log(`import() gives the same namespace as the static import: ${math === staticMath}`)

console.log("before importing lazy.js")
const lazy = await import("./lib/lazy.js")
console.log(lazy.greeting)
const lazyAgain = await import("./lib/lazy.js")
console.log(`a second import() gives the same namespace: ${lazy === lazyAgain}`)

await import("./lib/math.js").then((namespace) => {
  console.log(`import() with then: square(3) = ${namespace.square(3)}`)
})

//
// Loads the plugin of the name and runs its transform on the text. Each import() names its path
// in full, so the compiler knows every module the program can load.
//
async function applyPlugin(name, text) {
  let plugin
  if (name === "upper") {
    plugin = await import("./lib/plugins/upper.js")
  } else {
    plugin = await import("./lib/plugins/reverse.js")
  }
  return plugin.transform(text)
}

console.log(`plugin upper: ${await applyPlugin("upper", "modules")}`)
console.log(`plugin reverse: ${await applyPlugin("reverse", "modules")}`)

let firstError
try {
  await import("./lib/broken.js")
} catch (error) {
  firstError = error
  console.log(`importing broken.js rejected: ${error.message}`)
}
try {
  await import("./lib/broken.js")
} catch (error) {
  console.log(`a second import() rejects with the same error: ${error === firstError}`)
}

const pending = import("./lib/math.js")
console.log(`import() returns a ${pending.constructor.name}`)
await pending
console.log("dynamic-import.js ends")
