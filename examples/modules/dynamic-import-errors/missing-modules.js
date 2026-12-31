//
// Loads with import() modules that name something node's loader cannot find: a file, a package, a
// folder, a URL of another scheme, a built-in module node does not have and a file name with an
// escaped slash. Each rejects with the error of node's resolver, with its code, whether the import()
// itself names the thing or a static import of the module it loads does. Each import() makes a new
// error. import.source() of a module whose own import is broken never looks at that import, so it
// rejects as that of any JavaScript module does.
//

console.log("missing-modules.js starts")

//
// Calls `load` twice and prints the error of the first, whether the second gave an error of its own,
// and the ends of its URL and of the paths in its message.
//
async function report(description, load) {
  const errors = []
  for (let count = 0; count < 2; count += 1) {
    try {
      await load()
      console.log(`${description}: loaded`)
    } catch (error) {
      errors.push(error)
    }
  }
  const [first, second] = errors
  console.log(`${description}: ${first.name} ${first.code}, properties ${Object.keys(first)}`)
  if (first.url !== undefined) {
    console.log(`  the url ends ${first.url.split("/").at(-1)}`)
  }
  console.log(`  ${first.message.split(" '")[0].split(' "/')[0]}`)
  console.log(`  a new error each time: ${first !== second && first.message === second.message}`)
}

await report("a missing file", () => import("./no-such-file.js"))
await report("a missing package", () => import("no-such-package"))
await report("a folder", () => import("../link-errors/lib"))
await report("a web address", () => import("https://example.com/module.js"))
await report("an unknown built-in module", () => import("node:no-such-module"))
await report("a file with no extension", () => import("./missing-modules"))
await report("an unknown extension", () => import("../README" + ".md"))

await report("a module that imports a missing file", () => import("../link-errors/lib/imports-missing-file.js"))
await report("a module that imports a missing package", () => import("../link-errors/lib/imports-missing-package.js"))
await report("a module that imports a folder", () => import("../link-errors/lib/imports-folder.js"))
await report("a module that imports a web address", () => import("../link-errors/lib/imports-web-address.js"))
await report("a module that imports an unknown built-in", () => import("../link-errors/lib/imports-unknown-builtin.js"))
await report("a module that imports an escaped slash", () => import("../link-errors/lib/imports-encoded-separator.js"))

for (const load of [
  () => import.source("../link-errors/lib/imports-missing-file.js"),
  () => import.source("../link-errors/lib/imports-missing-package.js"),
  () => import.source("../link-errors/missing-export.js"),
]) {
  try {
    await load()
    console.log("never printed")
  } catch (error) {
    console.log(`import.source() rejected with a ${error.name}, code ${error.code}`)
  }
}

const linkErrors = []
for (let count = 0; count < 2; count += 1) {
  await import("../link-errors/missing-export.js").catch((error) => linkErrors.push(error))
}
console.log(`a module that fails to link gives a new error: ${linkErrors[0] !== linkErrors[1]}`)

const thrown = []
for (let count = 0; count < 2; count += 1) {
  await import("data:text/javascript,throw new Error('thrown')").catch((error) => thrown.push(error))
}
console.log(`a module that throws gives the same error: ${thrown[0] === thrown[1]}`)

console.log("missing-modules.js goes on after the rejections")
