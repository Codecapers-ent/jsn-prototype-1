//
// Calls import() and import.source() with specifiers built while the program runs. A computed
// specifier finds a module that a string-literal import brought into the program. When nothing is
// at the path, or no package of that name is in a node_modules folder, the promise rejects with
// ERR_MODULE_NOT_FOUND, as node's does. A source phase import of a JSON file asks for an import
// attribute, and of a JavaScript file rejects with ERR_SOURCE_PHASE_NOT_DEFINED.
//

console.log("computed-specifiers.js starts")

const folder = "./da" + "ta/"

// plain.js is in the program because the literal import below names it.
const literal = () => import("./data/plain.js")
const plain = await import(folder + "plain.js")
console.log(`a computed specifier finds a compiled-in module: ${typeof plain}`)
console.log(`the literal import gives the same namespace: ${plain === await literal()}`)

for (const specifier of [folder + "missing.js", "no-such-" + "package", "@scope/no-such-" + "package/file.js"]) {
  try {
    await import(specifier)
    console.log("never printed")
  } catch (error) {
    const url = error.url === undefined ? "no url" : `url ending ${error.url.slice(-11)}`
    console.log(`${specifier}: ${error.name} ${error.code}, ${url}, ${error.message.split(" imported from ")[0].replace(/'\/.*\//, "'.../")}`)
  }
}

for (const specifier of [folder + "missing.js", folder + "value.json", folder + "plain.js"]) {
  try {
    await import.source(specifier)
    console.log("never printed")
  } catch (error) {
    console.log(`import.source(${specifier}): ${error.name} ${error.code}`)
  }
}
