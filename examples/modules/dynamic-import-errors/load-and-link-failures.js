//
// Loads with import() modules that cannot run: modules that fail to link, because they import a
// name their dependency does not export, import a name two `export *` declarations make
// ambiguous, or make a source phase import, and a module with a syntax error. Loading and linking
// happen before any module of the graph runs, so none of them prints anything, and each promise
// rejects with a SyntaxError. The program goes on after each rejection, a second import() of the
// same module rejects the same way, and a module that loads is still imported.
//

console.log("load-and-link-failures.js starts")

//
// Waits for the import() promise and prints the name of the error it rejected with, or that it
// loaded.
//
async function report(description, promise) {
  try {
    await promise
    console.log(`${description}: loaded`)
  } catch (error) {
    console.log(`${description}: rejected with a ${error.name}`)
  }
}

await report("a missing export", import("../link-errors/missing-export.js"))
await report("the same module again", import("../link-errors/missing-export.js"))
await report("an ambiguous export *", import("../link-errors/ambiguous-star-export.js"))
await report("a circle of re-exports", import("../link-errors/circular-re-export.js"))
await report("a source phase import", import("../link-errors/source-phase-import.js"))
await report(
  "a syntax error",
  import("../../syntax-errors/duplicate-function-declaration.js"),
)
await report("a module that loads", import("../dynamic-import/lib/math.js"))

console.log("load-and-link-failures.js goes on after the rejections")
